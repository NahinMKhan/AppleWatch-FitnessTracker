import Foundation

/// Notices that the other arm is doing its share.
///
/// After a set, the watch arm often repeats the set's own beat with much smaller movement: it braces
/// or sways while the other arm works. Port of ml/src/seamless/otherarm.py.
struct OtherArm {
    enum Event: Equatable { case started, stopped }

    static let step = 4, need = 3               // frames between looks, looks in a row
    static let sure = 0.9, faded = 0.6          // beat + set probability to start, and to go on
    static let small = 0.02...0.8               // movement, as a share of the set's own
    static let again = 0.65                     // a "set" smaller than this at the same tempo was the other arm
    static let least = 5                        // repetitions that show a set's beat
    static let late = 31                        // frames until a window notices that it stopped
    private static let keep = 900               // frames, 144 s

    private typealias Move = SIMD8<Double>
    private var time = -1, frames: [Move] = [], active: [Double] = [], peaks: [Bool] = []
    private var period = 0.0, long = 0, size = 0.0, next = 0, limit = 0, run = 0, seen = 0
    private(set) var working = false
    /// The frame at which the other arm stopped.
    var end: Int { seen - Self.late }

    /// What a finished set looked like, to compare the next one with.
    struct Shape { let last: Int; let period, size: Double }

    mutating func add(_ o: MotionNet.Output) -> Event? {
        time += 1
        var m = Move()
        for i in 0..<6 { m[i] = Double(o.motion[i]) / (i < 3 ? 0.3 : 1.5) }
        frames.append(m); active.append(Double(o.active)); peaks.append(o.rep > 0.5)
        if frames.count > 2 * Self.keep {
            frames.removeFirst(Self.keep); active.removeFirst(Self.keep); peaks.removeFirst(Self.keep)
        }
        return period > 0 && time >= next ? look() : nil
    }

    mutating func clear() { (period, run, working) = (0, 0, false) }

    /// A set closed. Looks back at what happened since its last repetition.
    mutating func begin(_ reps: [Int]) -> Event? {
        clear()
        guard reps.count >= Self.least else { return nil }
        let shape = shape(reps), span = Double(reps.last! - reps[0])
        (period, size) = (shape.period, shape.size)
        long = Int(min(125, max(50, 0.7 * span)))
        next = max(reps.last! + 3, time + 1 - frames.count) + long      // older frames are gone
        limit = reps.last! + Int(1.4 * span) + 125
        var event: Event?
        while period > 0 && next <= time { event = look() ?? event }
        return event
    }

    func shape(_ reps: [Int]) -> Shape {
        let gaps = zip(reps.dropFirst(), reps).map { Double($0 - $1) }.sorted(), n = gaps.count
        return Shape(last: reps.last!, period: (gaps[(n - 1) / 2] + gaps[n / 2]) / 2, size: Self.size(frames[cut(reps[0], reps.last!)]))
    }

    /// Whether a new set is only the other arm repeating the one before.
    func repeats(_ old: Shape, _ reps: [Int]) -> Bool {
        guard reps.count > 1, reps[0] - old.last <= 375 else { return false }
        let new = shape(reps), tempo = new.period / old.period
        return tempo > 0.7 && tempo < 1.4 && new.size > 0 && new.size < Self.again * old.size
    }

    private func cut(_ a: Int, _ b: Int) -> Range<Int> {
        let first = time + 1 - frames.count, from = max(0, a - first)
        return from..<max(from, b - first)
    }

    private mutating func look() -> Event? {
        let e = next, r = cut(e - long, e), w = Array(frames[r])
        next += Self.step
        let quiet = Self.small.contains(Self.size(w[...]) / max(size, 1e-9))
        let score = Self.beat(w, period) + active[r].reduce(0, +) / Double(r.count)
        if !working {
            let ok = quiet && score >= Self.sure && Double(peaks[r].filter { $0 }.count) <= 0.02 * Double(long)
            run = ok ? run + 1 : 0
            if run >= Self.need { working = true; seen = e; return .started }
            if e > limit { period = 0 }
        } else if quiet && score >= Self.faded {
            seen = e
        } else if e - seen > Self.late {
            (period, working) = (0, false)
            return .stopped
        }
        return nil
    }

    private static func size(_ w: ArraySlice<Move>) -> Double {
        guard !w.isEmpty else { return 0 }
        let mean = w.reduce(Move(), +) / Double(w.count)
        return (w.reduce(0) { $0 + (($1 - mean) * ($1 - mean)).sum() } / Double(6 * w.count)).squareRoot()
    }

    /// Centred mean of k frames, k odd, with the ends repeated.
    private static func smooth(_ x: [Move], _ k: Int) -> [Move] {
        let p = Array(repeating: x[0], count: k / 2) + x + Array(repeating: x.last!, count: k / 2)
        var sum = p[..<k].reduce(Move(), +), out = [sum / Double(k)]
        for i in k..<p.count { sum += p[i] - p[i - k]; out.append(sum / Double(k)) }
        return out
    }

    /// How well a stretch of motion repeats itself at about the given tempo, up to 1.
    private static func beat(_ w: [Move], _ period: Double) -> Double {
        let slow = smooth(w, Int(1.5 * period + 0.5) | 1), x = zip(smooth(w, 3), slow).map { $0 - $1 }, n = x.count
        var best = 0.0
        for lag in max(3, Int(0.75 * period + 0.5))...max(3, Int(1.3 * period + 0.5)) {
            if Double(n - lag) < period { break }
            var ab = 0.0, aa = 0.0, bb = 0.0
            for i in 0..<(n - lag) { let a = x[i + lag], b = x[i]; ab += (a * b).sum(); aa += (a * a).sum(); bb += (b * b).sum() }
            best = max(best, ab / (aa * bb + 1e-9).squareRoot())
        }
        return best
    }
}
