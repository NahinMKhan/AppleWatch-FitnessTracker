import CoreMotion
import Foundation

/// Delivers wrist motion at 50 Hz on a background queue, and can start over with
/// fresh Core Motion objects when the stream dies.
final class MotionSource: @unchecked Sendable {
    typealias Handler = @Sendable (Sample) -> Void
    private let lock = NSLock()
    private var run = 0                      // samples from an older start are ignored
    private var health = MotionHealth()
    private var freshAt = MotionSource.now
    private var last: Sample?
    private var same = 0
    private var handler: Handler?
    private var failed: (@Sendable (String) -> Void)?

    /// Keeps counting while the watch sleeps, unlike the system uptime.
    static var now: Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9 }

    /// When the last usable sample arrived.
    var fresh: Double { lock.withLock { freshAt } }

    /// What arrived since the last call.
    func takeHealth() -> MotionHealth {
        lock.withLock { defer { health = MotionHealth() }; return health }
    }

    func start(_ handler: @escaping Handler, failed: @escaping @Sendable (String) -> Void) {
        lock.withLock { self.handler = handler; self.failed = failed; health = MotionHealth(); freshAt = Self.now }
        connect()
    }

    /// Checks one sample before anyone else sees it.
    private func receive(_ s: Sample, from id: Int) {
        let handler: Handler? = lock.withLock {
            guard id == run else { return nil }
            health.samples += 1
            guard s.uptime.isFinite, s.values.allSatisfy(\.isFinite) else { health.bad += 1; return nil }
            if let last {
                if s.uptime > last.uptime { health.longestGap = max(health.longestGap, s.uptime - last.uptime) }
                same = s.uptime <= last.uptime || s.values == last.values ? same + 1 : 0
            }
            last = s
            if same > 0 { health.repeated += 1 }
            if same < MotionWatch.frozen { freshAt = Self.now }
            return self.handler
        }
        handler?(s)
    }

    private func nextRun() -> Int {
        lock.withLock { run += 1; last = nil; same = 0; return run }
    }

    #if targetEnvironment(simulator)
    private var replay: Replay?
    var isAvailable: Bool { Replay.files != nil }

    private func connect() {
        replay?.cancel()
        let id = nextRun()
        replay = Replay { [weak self] in self?.receive($0, from: id) }
    }

    func restart() { connect() }
    func stop() { _ = nextRun(); replay?.cancel(); replay = nil }
    #else
    private var manager: CMMotionManager?
    var isAvailable: Bool { (manager ?? CMMotionManager()).isDeviceMotionAvailable }

    /// Apple allows one manager per app, so the old one is released before a new one exists.
    private func connect() {
        manager?.stopDeviceMotionUpdates()
        manager = nil
        let id = nextRun(), fresh = CMMotionManager(), queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        fresh.deviceMotionUpdateInterval = 1.0 / 50
        fresh.startDeviceMotionUpdates(to: queue) { [weak self] motion, error in
            guard let self else { return }
            guard let motion else {
                if let error { self.lock.withLock { id == self.run ? self.failed : nil }?(error.localizedDescription) }
                return
            }
            let a = motion.userAcceleration, g = motion.rotationRate, v = motion.gravity
            let q = motion.attitude.quaternion
            self.receive(Sample(uptime: motion.timestamp, values: [
                a.x, a.y, a.z, g.x, g.y, g.z, v.x, v.y, v.z, q.x, q.y, q.z, q.w
            ]), from: id)
        }
        manager = fresh
    }

    func restart() { connect() }

    func stop() {
        _ = nextRun()
        manager?.stopDeviceMotionUpdates()
        manager = nil
    }
    #endif
}

#if targetEnvironment(simulator)
/// The simulator has no motion sensors, so it plays back exported recordings
/// with rest between them. Set FITNESS_REPLAY to CSV paths separated by ":",
/// and FITNESS_REST to the seconds of rest. FITNESS_QUIET shortens the minutes
/// before a forgotten workout ends.
private final class Replay: @unchecked Sendable {
    static let files: [String]? = ProcessInfo.processInfo.environment["FITNESS_REPLAY"]?
        .split(separator: ":").map(String.init)
    private var stopped = false
    private let lock = NSLock()

    init(_ handler: @escaping @Sendable (Sample) -> Void) {
        Thread.detachNewThread { [self] in
            let pause = Double(ProcessInfo.processInfo.environment["FITNESS_REST"] ?? "") ?? 20
            var i = 0
            let start = ProcessInfo.processInfo.systemUptime
            func play(_ values: [Double]) -> Bool {
                let due = start + Double(i) / 50
                Thread.sleep(forTimeInterval: max(0, due - ProcessInfo.processInfo.systemUptime))
                if lock.withLock({ stopped }) { return false }
                handler(Sample(uptime: due, values: values))
                i += 1
                return true
            }
            // Never quite still, because a value that repeats means a broken sensor.
            func rest() -> Bool { play([0.001 * sin(Double(i)), 0, 0, 0, 0, 0, 0.1, 0.1, -0.99, 0, 0, 0, 1]) }
            for _ in 0..<150 where !rest() { return }
            for path in Self.files ?? [] {
                let set = Recording.samples(csv: (try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
                for s in set where !play(s.values) { return }
                for _ in 0..<Int(pause * 50) where !rest() { return }
            }
            while rest() {}
        }
    }

    func cancel() { lock.withLock { stopped = true } }
}
#endif
