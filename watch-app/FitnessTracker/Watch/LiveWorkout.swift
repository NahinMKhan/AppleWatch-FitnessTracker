import Combine
import CoreMotion
import Foundation
import HealthKit
import WatchKit

/// One set as the person sees it. Editable until the workout is saved.
struct LoggedSet: Identifiable, Codable {
    var id = UUID()
    let detected: DetectedSet
    let start, end: Date
    var exercise: String?
    var reps: Int
    var load: Load?
    /// True once the person has checked or changed the name.
    var confirmed = false

    var choices: [String] { detected.guesses.prefix(3).map(\.name).filter { $0 != "Other" } }
    var unsure: Bool { exercise == nil }
}

extension WristFrame {
    /// Core Motion's axes follow the case, so read how the watch is worn.
    static var current: WristFrame {
        let device = WKInterfaceDevice.current()
        return WristFrame(rightWrist: device.wristLocation == .right, turned: device.crownOrientation == .left)
    }
}

/// Start once, lift, end once. Sets, names, repetitions and rest are found
/// from motion. Nothing on this path needs the phone or a network.
@MainActor
final class LiveWorkout: NSObject, ObservableObject {
    enum Phase { case idle, starting, running, summary }

    @Published private(set) var phase = Phase.idle
    @Published private(set) var live = WorkoutEngine.Live()
    @Published private(set) var liveStart: Date?
    @Published private(set) var restStart: Date?
    @Published private(set) var startedAt: Date?
    @Published private(set) var saving = false
    @Published var sets: [LoggedSet] = []
    @Published var message: String?

    private let recorder: MotionRecorder
    private let manager = CMMotionManager()
    private let health = HKHealthStore()
    private var session: HKWorkoutSession?
    private var stream: MotionStream?
    private var restAlert: Task<Void, Never>?
    private var includeHeartRate = false
    private var attempt = UUID()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()

    init(recorder: MotionRecorder) {
        self.recorder = recorder
        super.init()
        // A crash or empty battery must not lose finished sets.
        let saved = Drafts.load()
        if !saved.isEmpty {
            sets = saved
            phase = .summary
            message = "Recovered \(saved.count) sets from your last workout."
        }
    }

    // MARK: Workout

    func start(heartRate: Bool) {
        guard phase == .idle else { return }
        guard manager.isDeviceMotionAvailable else {
            message = "Motion is unavailable. The workout did not start."
            return
        }
        guard let net = MotionNet.bundled() else {
            message = "The exercise model is missing. Use Data Collection."
            return
        }
        phase = .starting
        includeHeartRate = heartRate
        let id = UUID()
        attempt = id
        recorder.memory = recorder.memory.matching(net.id)
        stream = MotionStream(WorkoutEngine(net: net, frame: .current, memory: recorder.memory))
        Task {
            do {
                let type = HKObjectType.workoutType()
                try await health.requestAuthorization(toShare: [type], read: [])
                guard attempt == id, phase == .starting else { return }
                guard health.authorizationStatus(for: type) == .sharingAuthorized else {
                    fail("Allow Workouts for FitnessTracker in Health settings to track with your wrist down.")
                    return
                }
                let config = HKWorkoutConfiguration()
                config.activityType = .traditionalStrengthTraining
                config.locationType = .indoor
                let run = try HKWorkoutSession(healthStore: health, configuration: config)
                run.delegate = self
                session = run
                run.startActivity(with: Date())
            } catch {
                if attempt == id { fail(error.localizedDescription) }
            }
        }
    }

    private func fail(_ reason: String) {
        teardown()
        phase = .idle
        message = reason
    }

    func cancelStart() {
        guard phase == .starting else { return }
        teardown()
        phase = .idle
    }

    private func teardown() {
        attempt = UUID()
        manager.stopDeviceMotionUpdates()
        restAlert?.cancel()
        session?.delegate = nil
        session?.end()
        session = nil
        stream = nil
        live = .init()
        liveStart = nil
        restStart = nil
    }

    private func beginMotion() {
        guard phase == .starting, let stream else { return }
        phase = .running
        startedAt = Date()
        sets = []
        manager.deviceMotionUpdateInterval = 1.0 / 50
        manager.startDeviceMotionUpdates(to: queue) { @Sendable [weak self] motion, error in
            guard let motion else {
                if let error { Task { @MainActor in self?.message = error.localizedDescription } }
                return
            }
            let a = motion.userAcceleration, g = motion.rotationRate, v = motion.gravity
            let q = motion.attitude.quaternion
            let sample = Sample(uptime: motion.timestamp, values: [
                a.x, a.y, a.z, g.x, g.y, g.z, v.x, v.y, v.z, q.x, q.y, q.z, q.w
            ])
            guard let (live, done) = stream.add(sample) else { return }
            Task { @MainActor in self?.update(live, done) }
        }
    }

    private func update(_ new: WorkoutEngine.Live, _ done: DetectedSet?) {
        guard phase == .running else { return }
        // Haptics disturb the pulse sensor, so stay quiet while it is recorded.
        if new.reps > live.reps && !includeHeartRate { WKInterfaceDevice.current().play(.click) }
        if live != new { live = new }
        let start = new.start.map(date)
        if (start == nil) != (liveStart == nil) { liveStart = start }
        if start != nil { restAlert?.cancel(); restStart = nil }
        if let done { log(done) }
    }

    private func date(_ uptime: Double) -> Date {
        Date(timeIntervalSinceNow: uptime - ProcessInfo.processInfo.systemUptime)
    }

    private func log(_ found: DetectedSet) {
        let best = found.guesses.first
        let name = best.flatMap { $0.probability >= WorkoutEngine.nameThreshold && $0.name != "Other" ? $0.name : nil }
        let set = LoggedSet(detected: found, start: date(found.start), end: date(found.end), exercise: name,
                            reps: found.repTimes.count, load: name.flatMap(load(for:)))
        sets.append(set)
        Drafts.store(set)
        stream?.previous = name ?? stream?.previous
        restStart = set.end
        if !includeHeartRate { WKInterfaceDevice.current().play(.success) }
        scheduleRestAlert(from: set.end)
    }

    private func scheduleRestAlert(from end: Date) {
        restAlert?.cancel()
        let target = UserDefaults.standard.object(forKey: "restTarget") as? Int ?? 90
        guard target > 0 else { return }
        // The workout session keeps the app running, so a plain timer is enough.
        restAlert = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, Double(target) + end.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self, self.restStart != nil else { return }
            WKInterfaceDevice.current().play(.notification)
        }
    }

    // MARK: Corrections

    /// The weight used last in this workout, otherwise the last one ever.
    func load(for exercise: String) -> Load? {
        sets.last { $0.exercise == exercise && $0.load != nil }?.load ?? recorder.load(for: exercise)
    }

    func rename(_ id: UUID, to name: String) {
        guard let i = sets.firstIndex(where: { $0.id == id }) else { return }
        sets[i].exercise = name
        sets[i].confirmed = true
        sets[i].load = load(for: name)
        recorder.memory.forget(features: sets[i].detected.features)
        recorder.memory.learn(name, features: sets[i].detected.features)
        stream?.memory = recorder.memory
        if i == sets.count - 1 { stream?.previous = name }
        Drafts.store(sets[i])
    }

    func setLoad(_ load: Load, for id: UUID) {
        guard let i = sets.firstIndex(where: { $0.id == id }), let name = sets[i].exercise else { return }
        sets[i].load = load
        Drafts.store(sets[i])
        recorder.remember(load, for: name)
    }

    func setReps(_ reps: Int, for id: UUID) {
        guard let i = sets.firstIndex(where: { $0.id == id }) else { return }
        sets[i].reps = reps
        Drafts.store(sets[i])
    }

    func remove(_ id: UUID) {
        if let set = sets.first(where: { $0.id == id }) { recorder.memory.forget(features: set.detected.features) }
        sets.removeAll { $0.id == id }
        Drafts.remove(id)
        stream?.memory = recorder.memory
    }

    // MARK: Finish

    func end() {
        guard phase == .running else { return }
        manager.stopDeviceMotionUpdates()
        if let last = stream?.finish() { log(last) }
        teardown()
        phase = .summary
    }

    /// Writes each set through the same CSV and phone sync used by Data Collection.
    func save() async {
        guard phase == .summary, !saving else { return }
        saving = true
        defer { saving = false }
        do {
            for set in sets where set.exercise != nil {
                let recording = recorder.recording(for: set, heartRate: includeHeartRate)
                let pulses = await HeartRate.samples(for: recording)
                try await Task.detached {
                    let url = RecordingFiles.url(recording.id)
                    try recording.csv(pulses: pulses).write(to: url, atomically: true, encoding: .utf8)
                    RecordingFiles.excludeFromBackup(url)
                }.value
                recorder.finishLive(recording)
                sets.removeAll { $0.id == set.id }
                Drafts.remove(set.id)
            }
            discardDrafts()
            startedAt = nil
            phase = .idle
            RecordingSync.shared.sendPending()
        } catch {
            message = "Could not save every set. Try again. \(error.localizedDescription)"
        }
    }

    private func discardDrafts() {
        sets.forEach { Drafts.remove($0.id) }
        sets = []
    }

    func discard() {
        discardDrafts()
        startedAt = nil
        phase = .idle
    }
}

/// One small file per finished set until the workout is saved.
private enum Drafts {
    private static let queue = DispatchQueue(label: "drafts", qos: .utility)
    private static let folder = URL.applicationSupportDirectory.appendingPathComponent("live", isDirectory: true)
    private static func url(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".json") }

    static func store(_ set: LoggedSet) {
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(set).write(to: url(set.id), options: .atomic)
        }
    }

    static func remove(_ id: UUID) { queue.async { try? FileManager.default.removeItem(at: url(id)) } }

    static func load() -> [LoggedSet] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { try? JSONDecoder().decode(LoggedSet.self, from: Data(contentsOf: $0)) }
            .sorted { $0.start < $1.start }
    }
}

/// Owns the engine on the sensor queue. The lock covers edits from the UI.
private final class MotionStream: @unchecked Sendable {
    private let lock = NSLock()
    private let engine: WorkoutEngine
    private var last = WorkoutEngine.Live()

    init(_ engine: WorkoutEngine) { self.engine = engine }

    var memory: PersonalMemory {
        get { lock.withLock { engine.memory } }
        set { lock.withLock { engine.memory = newValue } }
    }

    var previous: String? {
        get { lock.withLock { engine.previous } }
        set { lock.withLock { engine.previous = newValue } }
    }

    /// Nil when nothing visible changed.
    func add(_ sample: Sample) -> (WorkoutEngine.Live, DetectedSet?)? {
        lock.withLock {
            let done = engine.add(sample)
            guard done != nil || engine.live != last else { return nil }
            last = engine.live
            return (last, done)
        }
    }

    func finish() -> DetectedSet? { lock.withLock { engine.finish() } }
}

extension LiveWorkout: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            switch toState {
            case .running: self.beginMotion()
            case .ended, .stopped:
                // Another app took over the workout. Keep every set found so far.
                if self.phase == .running {
                    self.end()
                    self.message = "Another workout started, so this one ended. Your sets are here."
                } else {
                    self.cancelStart()
                }
            default: break
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            guard self.session === workoutSession else { return }
            if self.phase == .running { self.end() } else { self.cancelStart() }
            self.message = error.localizedDescription
        }
    }
}
