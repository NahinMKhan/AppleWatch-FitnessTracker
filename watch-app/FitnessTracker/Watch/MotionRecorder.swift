import CoreMotion
import Foundation
import Combine
import HealthKit
import WatchKit

@MainActor
final class MotionRecorder: NSObject, ObservableObject {
    static let shared = MotionRecorder()

    @Published private(set) var workout: Workout
    @Published private(set) var participants: [UUID]
    @Published private(set) var startedAt: Date?
    @Published private(set) var count: Int?
    @Published private(set) var liveReps: Int?
    @Published private(set) var pending: Recording?
    @Published private(set) var saving = false
    @Published var message: String?
    @Published var review = Review() {
        didSet {
            if pending != nil { persistReview() }
        }
    }

    /// Apple allows one manager per app, so this one exists only while a set is recorded.
    private var manager: CMMotionManager?
    private var active: Recording?
    private let draftURL = URL.applicationSupportDirectory.appendingPathComponent("pending.json")
    private var unreadableDraft = false
    private let defaults = UserDefaults.standard

    @Published private(set) var library = ExerciseLibrary()
    private var profileKey: String { "library.v1.\(workout.participant)" }
    private var memoryKey: String { "memory.v1.\(workout.participant)" }

    /// Movements this participant confirmed during hands-free workouts.
    @Published var memory = PersonalMemory() {
        didSet { if memory != oldValue { defaults.set(try? JSONEncoder().encode(memory), forKey: memoryKey) } }
    }

    /// Exercises usually done one side at a time, and how many workouts had each exercise.
    @Published var eachSide: Set<String> = [] { didSet { defaults.set(Array(eachSide), forKey: "eachSide.\(workout.participant)") } }
    @Published private(set) var done: [String: Int] = [:]

    /// The sets of the last workout that had each exercise.
    @Published private(set) var past: [String: [PastSet]] = [:]

    func remember(_ sets: [String: [PastSet]]) {
        for name in sets.keys { done[name, default: 0] += 1 }
        defaults.set(done, forKey: "done.\(workout.participant)")
        past.merge(sets) { $1 }
        defaults.set(try? JSONEncoder().encode(past), forKey: "past.\(workout.participant)")
    }

    private func loadLibrary() {
        eachSide = Set(defaults.stringArray(forKey: "eachSide.\(workout.participant)") ?? [])
        done = defaults.dictionary(forKey: "done.\(workout.participant)") as? [String: Int] ?? [:]
        past = defaults.data(forKey: "past.\(workout.participant)")
            .flatMap { try? JSONDecoder().decode([String: [PastSet]].self, from: $0) } ?? [:]
        library = defaults.data(forKey: profileKey).flatMap {
            try? JSONDecoder().decode(ExerciseLibrary.self, from: $0)
        } ?? ExerciseLibrary()
        library.names.removeAll(where: Exercises.all.contains)      // someone added it before the app had it
        memory = defaults.data(forKey: memoryKey).flatMap {
            try? JSONDecoder().decode(PersonalMemory.self, from: $0)
        } ?? PersonalMemory()
    }

    private func storeLibrary() {
        defaults.set(try? JSONEncoder().encode(library), forKey: profileKey)
    }

    func forgetExamples() {
        library.errors.removeAll()
        memory = PersonalMemory()
        storeLibrary()
    }

    func addExercise(_ raw: String) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let reserved = SetView.exercises + library.names + [AutoDetector.mode, "Walking", "Rest", "Other"]
        guard Exercises.valid(name),
              !reserved.contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame })
        else { return false }
        library.names.append(name)
        storeLibrary()
        return true
    }

    private override init() {
        let decoder = JSONDecoder()
        let current = defaults.data(forKey: "workout").flatMap { try? decoder.decode(Workout.self, from: $0) } ?? Workout()
        workout = current
        participants = defaults.data(forKey: "participants").flatMap { try? decoder.decode([UUID].self, from: $0) } ?? [current.participant]
        super.init()
        loadLibrary()
        persistWorkout()
        if FileManager.default.fileExists(atPath: draftURL.path) {
            do {
                let saved = try decoder.decode(Recording.self, from: Data(contentsOf: draftURL))
                if FileManager.default.fileExists(atPath: RecordingFiles.url(saved.id).path) {
                    try finish(saved)
                } else {
                    pending = saved
                    review = saved.review
                }
            } catch is DecodingError {
                // Preserve an incompatible draft for recovery without overwriting it on the next set.
                let backup = draftURL.deletingLastPathComponent().appendingPathComponent("unreadable-\(UUID()).json")
                do {
                    try FileManager.default.moveItem(at: draftURL, to: backup)
                    message = "An unreadable draft was archived on this watch."
                } catch {
                    unreadableDraft = true
                    message = error.localizedDescription
                }
            } catch {
                unreadableDraft = true
                message = "Could not recover the last set. \(error.localizedDescription)"
            }
        }
    }

    private func persistWorkout() {
        defaults.set(try? JSONEncoder().encode(workout), forKey: "workout")
        defaults.set(try? JSONEncoder().encode(participants), forKey: "participants")
    }

    func newWorkout(for participant: UUID) {
        if !participants.contains(participant) { participants.append(participant) }
        workout = Workout(participant: participant)
        loadLibrary()
        persistWorkout()
    }

    private func key(_ exercise: String) -> String {
        "load.\(workout.participant).\(exercise)"
    }

    func load(for exercise: String) -> Load? {
        defaults.data(forKey: key(exercise)).flatMap { try? JSONDecoder().decode(Load.self, from: $0).pounds }
    }

    func remember(_ load: Load, for exercise: String) {
        objectWillChange.send()
        defaults.set(try? JSONEncoder().encode(load.pounds), forKey: key(exercise))
    }

    @Published private(set) var preparing = false
    private let health = HKHealthStore()
    private var session: HKWorkoutSession?
    private var request: Recording?
    private var capture: SampleBuffer?
    private let sensorQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    func start(exercise: String, load: Load?, heartRate: Bool) {
        guard active == nil, pending == nil, !preparing else { return }
        // Sets from another day belong to another workout.
        if let last = workout.lastEnd, last.timeIntervalSinceNow < -3 * 60 * 60 { newWorkout(for: workout.participant) }
        guard !unreadableDraft else {
            message = "Previous set is unavailable. Unlock the watch and reopen the app to retry."
            return
        }
        guard CMMotionManager().isDeviceMotionAvailable else {
            message = "Motion is unavailable. Recording did not start."
            return
        }
        preparing = true
        let plan = Recording(workout: workout, exercise: exercise, load: load?.pounds, includeHeartRate: heartRate)
        request = plan
        Task {
            do {
                let type = HKObjectType.workoutType()
                try await health.requestAuthorization(toShare: [type], read: [])
                guard request?.id == plan.id else { return }
                guard health.authorizationStatus(for: type) == .sharingAuthorized else {
                    cancelStart("Allow Workouts for FitnessTracker in Health settings to record with your wrist down.")
                    return
                }
                let config = HKWorkoutConfiguration()
                config.activityType = exercise == "Walking" ? .walking : .traditionalStrengthTraining
                let run = try HKWorkoutSession(healthStore: health, configuration: config)
                session = run
                run.delegate = self
                run.startActivity(with: Date())
            } catch {
                if request?.id == plan.id { cancelStart(error.localizedDescription) }
            }
        }
    }

    func cancelStart(_ reason: String? = nil) {
        guard preparing else { return }
        request = nil
        preparing = false
        session?.end()
        session = nil
        message = reason
    }

    private func beginMotion() {
        guard let plan = request else { return }
        request = nil
        preparing = false
        let recording = Recording(workout: workout, exercise: plan.exercise, load: plan.load,
                                  includeHeartRate: plan.includeHeartRate)
        active = recording
        startedAt = recording.start
        count = 0
        let buffer = SampleBuffer(exercise: recording.exercise, library: library)
        liveReps = buffer.snapshot().estimates[recording.exercise]
        capture = buffer
        let id = recording.id
        let origin = recording.startUptime
        let manager = CMMotionManager()
        self.manager = manager
        manager.deviceMotionUpdateInterval = 1.0 / 50
        manager.startDeviceMotionUpdates(to: sensorQueue) { @Sendable [weak self] motion, error in
            guard error == nil, let motion else {
                Task { @MainActor in
                    if self?.active?.id == id { self?.stop(trigger: "motion_error") }
                }
                return
            }
            guard motion.timestamp >= origin else { return }
            let a = motion.userAcceleration
            let g = motion.rotationRate
            let gravity = motion.gravity
            let q = motion.attitude.quaternion
            let (n, reps, changed) = buffer.append(Sample(uptime: motion.timestamp, values: [
                a.x, a.y, a.z, g.x, g.y, g.z, gravity.x, gravity.y, gravity.z, q.x, q.y, q.z, q.w
            ]))
            if changed || n == 1 || n.isMultiple(of: 10) {
                Task { @MainActor in
                    guard let self, self.active?.id == id, n > (self.count ?? 0) else { return }
                    self.count = n
                    let tap = RepFeedback.shouldTap(previous: self.liveReps, current: reps,
                                                    sameExercise: true,
                                                    heartRate: self.active?.includeHeartRate != false)
                    if self.liveReps != reps { self.liveReps = reps }
                    if tap { WKInterfaceDevice.current().play(.click) }
                }
            }
        }
    }

    func stop(trigger: String = "manual") {
        guard var recording = active else { return }
        recording.end = Date()
        manager?.stopDeviceMotionUpdates()
        manager = nil
        let snapshot = capture?.snapshot()
        recording.samples = snapshot?.samples ?? []
        liveReps = nil
        capture = nil
        session?.end()
        session = nil
        recording.trigger = trigger == "manual" && recording.incompleteMotion ? "motion_gap" : trigger
        active = nil
        startedAt = nil
        count = nil
        guard !recording.samples.isEmpty else {
            message = "No motion samples. Nothing saved."
            return
        }
        review = Review()
        if recording.trigger == "manual" {
            review.reps = snapshot?.estimates[recording.exercise]
        }
        pending = recording
        persistReview()
        if !recording.isAuto && recording.load == nil { Task { await save() } }
    }

    func relabel(_ label: String) {
        guard var set = pending, set.isAuto, label != set.exercise else { return }
        set.exercise = label
        set.number = workout.nextSet(for: label)
        set.load = nil
        pending = set
        review.reps = set.estimate(for: label)
    }

    func setAutoLoad(_ load: Load) {
        guard pending?.isAuto == true else { return }
        pending?.load = load
        persistReview()
    }

    private func persistReview() {
        pending?.review = review
        do {
            try FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(pending).write(to: draftURL, options: .atomic)
            RecordingFiles.excludeFromBackup(draftURL)
        } catch {
            message = "Keep this app open until you save the set. \(error.localizedDescription)"
        }
    }

    func save(teach: Bool = false) async {
        guard !saving, let recording = pending, recording.readyToSave else { return }
        saving = true
        defer { saving = false }
        do {
            let pulses = await HeartRate.samples(for: recording)
            try await Task.detached {
                let url = RecordingFiles.url(recording.id)
                try recording.csv(pulses: pulses).write(to: url, atomically: true, encoding: .utf8)
                RecordingFiles.excludeFromBackup(url)
            }.value
            try finish(recording)
            RecordingSync.shared.sendPending()
            if teach, !recording.incompleteMotion, recording.trigger == "manual" {
                let frame = WristFrame.current
                guard let net = MotionNet.bundled(),
                      let features = await Task.detached(operation: {
                          WorkoutEngine.features(of: recording.samples, net: net, frame: frame)
                      }).value else {
                    message = "Saved. For learning, record at least 7 seconds of movement."
                    return
                }
                memory = memory.matching(net.id)
                memory.learn(recording.exercise, features: features)
                if let reps = recording.review.reps {
                    library.calibrate(recording.exercise, samples: recording.samples, reps: reps)
                }
                storeLibrary()
                message = "Saved. The watch will recognize this movement in your next workout."
                return
            }
            message = recording.incompleteMotion ? "Saved partial motion. Repeat the set for complete data." : "Saved \(recording.samples.count) samples on this watch."
        } catch {
            message = "Could not finish saving. Try again. \(error.localizedDescription)"
        }
    }

    private func finish(_ set: Recording) throws {
        workout.finish(set)
        persistWorkout()
        try discard()
    }

    /// Converts a set from a hands-free workout to the shared recording format.
    func recording(for set: LoggedSet, heartRate: Bool) -> Recording {
        var result = Recording(id: set.id, workout: workout, exercise: set.exercise, load: set.load ?? Load(),
                               includeHeartRate: heartRate, start: set.start, uptime: set.detected.start)
        if set.load == nil { result.load = nil }
        result.end = set.end
        result.samples = set.detected.samples
        result.review.reps = set.reps
        result.autoDetected = true
        result.suggestedExercise = set.detected.guesses.first?.name
        result.labelConfirmed = set.confirmed
        result.nameSure = set.sure
        result.addedByHand = set.byHand
        result.review.rir = set.repsLeft
        result.eachSide = set.eachSide ?? eachSide.contains(set.exercise)
        result.slowdown = set.slowdown
        result.trigger = "auto"
        return result
    }

    /// A name fixed on the phone teaches the watch like one fixed on the wrist.
    func apply(correction id: UUID, exercise: String, pounds: Double?, named: Bool) async {
        if let pounds { remember(Load(weight: pounds), for: exercise) }
        guard named else { return }
        if !SetView.exercises.contains(exercise) { _ = addExercise(exercise) }
        let frame = WristFrame.current
        guard let net = MotionNet.bundled(), let features = await Task.detached(operation: { () -> [Float]? in
            guard let csv = try? String(contentsOf: RecordingFiles.url(id), encoding: .utf8) else { return nil }
            return WorkoutEngine.features(of: Recording.samples(csv: csv), net: net, frame: frame)
        }).value else { return }
        memory = memory.matching(net.id)
        memory.correct(exercise, features: features)
    }

    func finishLive(_ set: Recording) {
        workout.finish(set)
        persistWorkout()
    }

    func discard() throws {
        if FileManager.default.fileExists(atPath: draftURL.path) {
            try FileManager.default.removeItem(at: draftURL)
        }
        pending = nil
    }
}

private final class SampleBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Sample] = []

    private let exercise: String
    private var counters = RepCounters()

    init(exercise: String, library: ExerciseLibrary) {
        counters.personal = library.profiles
        self.exercise = exercise
    }

    func append(_ sample: Sample) -> (Int, Int?, Bool) {
        lock.lock()
        defer { lock.unlock() }
        samples.append(sample)
        let before = counters[exercise]
        if before != nil { counters.add(sample) }
        let reps = counters[exercise]
        return (samples.count, reps, before != reps)
    }

    func snapshot() -> (samples: [Sample], estimates: [String: Int]) {
        lock.lock()
        defer { lock.unlock() }
        return (samples, counters.estimates)
    }
}

extension MotionRecorder: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession,
                                    didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            switch toState {
            case .running: self.beginMotion()
            case .ended, .stopped, .paused:
                self.cancelStart("Workout interrupted.")
                self.stop(trigger: "workout_interrupted")
            default: break
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            self.cancelStart(error.localizedDescription)
            self.stop(trigger: "workout_error")
            self.message = error.localizedDescription
        }
    }
}
