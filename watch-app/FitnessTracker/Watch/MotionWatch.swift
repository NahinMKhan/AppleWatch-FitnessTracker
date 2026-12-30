import Foundation

/// Decides what to do when motion stops arriving. Free of Core Motion so tests can run it.
struct MotionWatch {
    enum Action: Equatable { case none, resumeSession, restartMotion }
    /// Real sensors never repeat a value this often, so repeats mean the stream is frozen.
    static let frozen = 25
    static let patience = 2.5                // seconds without a fresh sample
    private(set) var tries = 0
    private var next = 0.0

    /// One restart usually goes unnoticed. After that the lifter has to know.
    var blind: Bool { tries > 1 }

    /// Call every second. `fresh` is when the last usable sample arrived.
    mutating func check(now: Double, fresh: Double, paused: Bool) -> Action {
        guard now - fresh >= Self.patience else {
            tries = 0
            next = 0
            return .none
        }
        guard now >= next else { return .none }
        tries += 1
        next = now + min(30, 3 * pow(2, Double(tries - 1)))
        return paused && tries == 1 ? .resumeSession : .restartMotion
    }

    /// The app itself was asleep, so nothing is known about the sensors yet.
    mutating func woke(at now: Double) { next = max(next, now + Self.patience) }
}

/// Whether a stream of samples is alive. A new one has to prove it with a changing value,
/// so restarting a frozen sensor does not look like a cure.
struct Pulsing {
    private var last: Sample?
    private var same = MotionWatch.frozen

    mutating func alive(_ s: Sample, _ health: inout MotionHealth) -> Bool {
        if let last {
            health.longestGap = max(health.longestGap, s.uptime - last.uptime)
            same = s.uptime <= last.uptime || s.values == last.values ? same + 1 : 0
            if same > 0 { health.repeated += 1 }
        }
        last = s
        return same < MotionWatch.frozen
    }
}

/// What the sensors delivered, for the workout's diary.
struct MotionHealth: Codable {
    var samples = 0, bad = 0, repeated = 0
    var longestGap = 0.0                     // seconds between sensor timestamps
}
