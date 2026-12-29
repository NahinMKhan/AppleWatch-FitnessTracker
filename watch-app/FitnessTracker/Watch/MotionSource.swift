import CoreMotion
import Foundation

/// Delivers wrist motion at 50 Hz on a background queue.
final class MotionSource {
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInitiated
        return q
    }()

    #if targetEnvironment(simulator)
    private var replay: Replay?
    var isAvailable: Bool { Replay.files != nil }

    func start(_ handler: @escaping @Sendable (Sample) -> Void, failed: @escaping @Sendable (String) -> Void) {
        replay = Replay(handler)
    }

    func stop() { replay?.cancel(); replay = nil }
    #else
    var isAvailable: Bool { manager.isDeviceMotionAvailable }

    func start(_ handler: @escaping @Sendable (Sample) -> Void, failed: @escaping @Sendable (String) -> Void) {
        manager.deviceMotionUpdateInterval = 1.0 / 50
        manager.startDeviceMotionUpdates(to: queue) { motion, error in
            guard let motion else {
                if let error { failed(error.localizedDescription) }
                return
            }
            let a = motion.userAcceleration, g = motion.rotationRate, v = motion.gravity
            let q = motion.attitude.quaternion
            handler(Sample(uptime: motion.timestamp, values: [
                a.x, a.y, a.z, g.x, g.y, g.z, v.x, v.y, v.z, q.x, q.y, q.z, q.w
            ]))
        }
    }

    func stop() { manager.stopDeviceMotionUpdates() }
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
            let rest = Double(ProcessInfo.processInfo.environment["FITNESS_REST"] ?? "") ?? 20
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
            let still = [0, 0, 0, 0, 0, 0, 0.1, 0.1, -0.99, 0, 0, 0, 1]
            for _ in 0..<150 where !play(still) { return }
            for path in Self.files ?? [] {
                let set = Recording.samples(csv: (try? String(contentsOfFile: path, encoding: .utf8)) ?? "")
                for s in set where !play(s.values) { return }
                for _ in 0..<Int(rest * 50) where !play(still) { return }
            }
            while play(still) {}
        }
    }

    func cancel() { lock.withLock { stopped = true } }
}
#endif
