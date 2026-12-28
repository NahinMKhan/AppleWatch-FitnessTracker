import CoreMotion
import Foundation
import Combine
import HealthKit
import WatchKit

@MainActor
final class MotionRecorder: NSObject, ObservableObject {
    @Published private(set) var workout: Workout
    @Published private(set) var participants: [UUID]
    @Published private(set) var startedAt: Date?
    @Published private(set) var count: Int?
    @Published private(set) var liveReps: Int?
    @Published private(set) var detectedExercise: String?
    @Published private(set) var pending: Recording?
    @Published private(set) var saving = false
    @Published var message: String?
    @Published var review = Review() {
        didSet {
            if pending != nil { persistReview() }
        }
    }

    private let manager = CMMotionManager()
    private var active: Recording?
    private let draftURL = URL.applicationSupportDirectory.appendingPathComponent("pending.json")
    private var unreadableDraft = false
    private let defaults = UserDefaults.standard

    override init() {
        let decoder = JSONDecoder()
        let current = defaults.data(forKey: "workout").flatMap { try? decoder.decode(Workout.self, from: $0) } ?? Workout()
        workout = current
        participants = defaults.data(forKey: "participants").flatMap { try? decoder.decode([UUID].self, from: $0) } ?? [current.participant]
        super.init()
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
        guard !unreadableDraft else {
            message = "Previous set is unavailable. Unlock the watch and reopen the app to retry."
            return
        }
        guard manager.isDeviceMotionAvailable else {
            message = "Motion is unavailable. Recording did not start."
            return
        }
        if exercise == AutoDetector.mode && RecoFitModel.bundled == nil {
            message = "Auto Detect model unavailable. Use Data Collection."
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
        let buffer = SampleBuffer(exercise: recording.exercise)
        liveReps = recording.exercise == "Bicep Curl" ? 0 : nil
        capture = buffer
        let id = recording.id
        let origin = recording.startUptime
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
            let (n, reps, changed, prediction) = buffer.append(Sample(uptime: motion.timestamp, values: [
                a.x, a.y, a.z, g.x, g.y, g.z, gravity.x, gravity.y, gravity.z, q.x, q.y, q.z, q.w
            ]))
            if changed || n == 1 || n.isMultiple(of: 10) {
                Task { @MainActor in
                    guard let self, self.active?.id == id, n > (self.count ?? 0) else { return }
                    self.count = n
                    if self.detectedExercise != prediction { self.detectedExercise = prediction }
                    if self.liveReps == nil || reps == nil {
                        if self.liveReps != reps { self.liveReps = reps }
                        return
                    }
                    // Compare displayed counts so a queued sample refresh cannot double-tap.
                    if let reps, let previous = self.liveReps, reps > previous {
                        self.liveReps = reps
                        // Haptics can interrupt optical heart rate measurements.
                        if self.active?.includeHeartRate == false {
                            WKInterfaceDevice.current().play(.click)
                        }
                    }
                }
            }
        }
    }

    func stop(trigger: String = "manual") {
        guard var recording = active else { return }
        recording.end = Date()
        manager.stopDeviceMotionUpdates()
        let snapshot = capture?.snapshot()
        recording.samples = snapshot?.samples ?? []
        liveReps = nil
        detectedExercise = nil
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
        if recording.exercise == AutoDetector.mode {
            recording.autoDetected = true
            recording.suggestedExercise = snapshot?.prediction
            if recording.trigger == "manual" { recording.autoCurlCount = snapshot?.reps }
            if let label = recording.suggestedExercise {
                recording.exercise = label
                recording.number = workout.nextSet(for: label)
                if label == "Bicep Curl" { review.reps = recording.autoCurlCount }
            }
        } else if recording.trigger == "manual" {
            review.reps = snapshot?.reps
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
        review.reps = label == "Bicep Curl" ? set.autoCurlCount : nil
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

    func save() async {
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

    private var counter: CurlCounter?

    private var detector: AutoDetector?

    init(exercise: String) {
        if exercise == AutoDetector.mode, let model = RecoFitModel.bundled {
            detector = AutoDetector(model: model)
        }
        // Track the initial curls while waiting for the classifier to identify the set.
        counter = exercise == "Bicep Curl" || detector != nil ? CurlCounter() : nil
    }

    func append(_ sample: Sample) -> (Int, Int?, Bool, String?) {
        lock.lock()
        defer { lock.unlock() }
        samples.append(sample)
        let before = counter?.reps
        // The seventh motion value is gravity.x (after acceleration and rotation).
        counter?.add(time: sample.uptime, gravityX: sample.values[6])
        detector?.update(samples)
        let prediction = detector?.suggestion
        let showCount = detector == nil || prediction == "Bicep Curl"
        return (samples.count, showCount ? counter?.reps : nil, before != counter?.reps, prediction)
    }

    func snapshot() -> (samples: [Sample], reps: Int?, prediction: String?) {
        lock.lock()
        defer { lock.unlock() }
        return (samples, counter?.reps, detector?.suggestion)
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
