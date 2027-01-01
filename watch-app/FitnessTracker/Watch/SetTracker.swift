import Foundation

/// Turns a continuous stream of motion into sets, names and repetitions.
/// Port of ml/src/seamless/decode.py. Nothing here needs a button press.
struct SetTracker {
    struct Tuning {
        var on: Float = 0.8          // smoothed set probability that opens a set
        var off: Float = 0.35
        var smooth: Float = 0.12
        var back = 5.0               // seconds a set starts before it opens
        var far = 20.0               // seconds before a set opens in which its repetitions may lie
        var floor: Float = 0.1       // smallest peak worth considering as a repetition
        var bias = 0.85              // evidence added to each peak
        var steady = 5.0             // penalty for an uneven tempo
        var alike = 2.0              // evidence for two cycles in a row that move the same way
        var level = 0.5              // share of the set's usual height that moves the bar for a peak
        var usual = 0.5              // log odds of the usual peak at which the bar does not move
        var reach = 70               // frames; the longest gap between two repetitions
        var points = 12              // samples taken along a cycle
        var openReps = 4
        var quiet = 5.0              // seconds without evidence before closing
        var evidence: Float = 0.5
        var few = 2                  // a heavy set may be this short if it is convincing
        var clear: Float = 0.7       // smallest peak that makes such a set convincing
        var chain = 5.0              // or the total evidence of its repetitions
        var long = 8.0               // or this many seconds of exercise
        var again: Float = 0.5       // smallest peak when it repeats the previous exercise
        var sure = 0.6               // probability its name needs
        var other: Int?              // index of the name for unknown exercises
        var check = 5                // repetitions a set needs before its first and last one are checked
        var chestPress: Int?
        var chestDoubt = 3.8
        var doubt = 3.4              // evidence that one is not a repetition, before looking at them
        var alive = 3.0              // taken off by the set probability during the first
        var match = (first: 3.0, last: 2.7)     // by how much they move like the others
        var height = (first: 0.65, last: 0.8)   // and by their peaks, against the usual one
        var stretch = [0.75, 1, 1.3, 1.7]       // lengths to try, in usual repetitions
        var close = (kept: 1.0, dropped: 0.5)   // margins that leave the count in doubt
    }

    struct Peak {
        let frame: Int, height: Float
        var odds: Double { log(Double(height) / (1 - Double(height) + 1e-4)) }
    }

    struct Open {
        var start: Int
        fileprivate(set) var rhythm = Rhythm()
        var reps: [Int] = []
        var score: [Double]
        var features: [Double]
        var weight = 0.0
        var confirmed = false
        var lean = 0            // -1 or 1 when there may be one repetition fewer or more
    }

    static let hop = 8.0 / 50
    let tuning: Tuning
    private(set) var time = -1
    private(set) var open: Open?
    private(set) var end = 0
    private(set) var level: Float = 0     // smoothed set probability
    private var previous: Int?      // name of the last set
    private var earliest = 0        // first frame after the last set
    private var recent: [Peak] = []
    private var before: Float = 0
    private var newest: Float = 0
    private var track = Track()

    init(tuning: Tuning = Tuning()) { self.tuning = tuning }

    private var far: Int { Int((tuning.far / Self.hop).rounded()) }
    /// No set, open or still to come, starts before this frame.
    var oldest: Int { (open?.start ?? time) - far - tuning.reach }

    /// Height of the previous frame if it was a local maximum.
    private mutating func peak(_ p: Float) -> Float? {
        defer { before = newest; newest = p }
        return newest >= tuning.floor && newest > before && newest >= p ? newest : nil
    }

    /// Returns the set that just finished, if any.
    mutating func add(_ o: MotionNet.Output) -> Open? {
        time += 1
        level += tuning.smooth * (o.active - level)
        track.add(o.motion, o.active, keep: open == nil ? far + 2 * tuning.reach : nil)
        let top = peak(o.rep)
        if open == nil && level >= tuning.on {
            // The smoothed probability crosses late, so the first repetitions
            // have often been seen already.
            open = Open(start: max(earliest, time - Int((tuning.back / Self.hop).rounded())),
                        score: Array(repeating: 0, count: o.names.count),
                        features: Array(repeating: 0, count: o.features.count))
            for p in recent where p.frame >= max(earliest, time - far) { open!.rhythm.add(p, track, tuning) }
            end = time
        }
        guard var set = open else {
            if let top { recent = recent.filter { $0.frame >= time - far } + [Peak(frame: time - 1, height: top)] }
            return nil
        }
        if let top {
            set.rhythm.add(Peak(frame: time - 1, height: top), track, tuning)
            set.reps = set.rhythm.pick(tuning).peaks.map(\.frame)
        }
        if o.active > tuning.evidence {
            let w = Double(o.active)
            for i in set.score.indices { set.score[i] += w * Double(o.names[i]) }
            for i in set.features.indices { set.features[i] += w * Double(o.features[i]) }
            set.weight += w
        }
        if (top ?? 0) > 0.5 || level > tuning.off { end = time }
        if set.reps.count >= tuning.openReps { set.confirmed = true }
        open = set
        return Double(time - end) * Self.hop >= tuning.quiet ? close() : nil
    }

    /// Also called when the workout ends, so a final set is never lost.
    mutating func close() -> Open? {
        defer { open = nil; recent = [] }
        guard var set = open, !set.rhythm.isEmpty else { return nil }
        let (peaks, evidence) = set.rhythm.pick(tuning)
        set.reps = peaks.map(\.frame)
        if peaks.count > 1 {        // the first repetition began about one repetition earlier
            set.start = min(set.start, max(earliest, 2 * set.reps[0] - set.reps[1]))
        }
        end = max(end, set.reps.last!)
        earliest = end + 1
        guard set.confirmed || short(set, lowest: peaks.map(\.height).min()!, evidence) else { return nil }
        set.confirmed = true
        previous = name(set)
        let checked = edges(peaks)
        (set.reps, set.lean) = (checked.peaks.map(\.frame), checked.lean)
        return set
    }

    /// The repetitions without a movement into or out of position that was taken for the first or last one.
    /// That can only be told once the others show what a repetition of this set looks like.
    private func edges(_ peaks: [Peak]) -> (peaks: [Peak], lean: Int) {
        guard peaks.count >= tuning.check else { return (peaks, 0) }
        func median(_ x: [Double]) -> Double { let s = x.sorted(), n = s.count; return (s[(n - 1) / 2] + s[n / 2]) / 2 }
        let at = peaks.map { Double($0.frame) }, n = at.count
        let gap = median(zip(at.dropFirst(), at).map { $0 - $1 }), usual = median(peaks.map(\.odds))
        let shape = track.usual(at.dropLast(), tuning.points)
        guard shape.contains(where: { ($0 * $0).sum() > 0.001 }) else { return (peaks, 0) }     // a still wrist tells nothing
        func match(_ place: (Double) -> (Double, Double)) -> Double {
            tuning.stretch.map { let (a, b) = place(gap * $0); return track.match(shape, a, b) }.max()!
        }
        let begin = max(0, Int(at[0] - min(1.5 * gap, at[1] - at[0])))
        let first = tuning.alive * track.alive(begin, peaks[0].frame)
            + tuning.match.first * match { (at[0] - $0, at[0]) } + tuning.height.first * (peaks[0].odds - usual)
        let last = tuning.match.last * match { (at[n - 2], at[n - 2] + $0) } + tuning.height.last * (peaks[n - 1].odds - usual)
        // close() has just updated previous from this set, before personalization.
        let threshold = tuning.chestPress != nil && previous == tuning.chestPress ? tuning.chestDoubt : tuning.doubt
        let spare = first + last - threshold
        if spare >= 0 { return (peaks, spare < tuning.close.kept ? -1 : 0) }
        // Ordinary ones score 5.0 and 2.4, so the one further below its usual score goes.
        return (first - 5.0 < last - 2.4 ? Array(peaks.dropFirst()) : Array(peaks.dropLast()), spare >= -tuning.close.dropped ? 1 : 0)
    }

    /// Motion stopped, so nothing before now belongs to the next set, and a peak
    /// in the newest frame needs no later one to confirm it.
    mutating func interrupt() -> Open? {
        if open != nil, let top = peak(0) { open!.rhythm.add(Peak(frame: time, height: top), track, tuning) }
        defer { earliest = time + 1; (before, newest) = (0, 0) }
        return close()
    }

    private func name(_ set: Open) -> Int? { set.score.indices.max { set.score[$0] < set.score[$1] } }

    /// Whether a set that ended early was a heavy one rather than a stray movement.
    private func short(_ set: Open, lowest: Float, _ evidence: Double) -> Bool {
        guard set.reps.count >= tuning.few, set.weight > 0, let name = name(set), name != tuning.other else { return false }
        if name == previous && lowest >= tuning.again { return true }
        let scores = set.score.map { $0 / set.weight }
        let probability = 1 / scores.reduce(0) { $0 + exp($1 - scores[name]) }
        return probability >= tuning.sure
            && (lowest >= tuning.clear || evidence >= tuning.chain || set.weight * Self.hop >= tuning.long)
    }
}

/// The motion of the last frames, for comparing one repetition with the one before.
struct Track {
    /// Acceleration and rotation in units of a usual movement. The last two places stay empty.
    private typealias Move = SIMD8<Double>
    private var raw: [Move] = []
    private var frames: [Move] = []
    private var active: [Float] = []        // set probability of the same frames
    private var first = 0           // frame number of frames[0]

    /// A frame is the mean of three, so it is complete once the next one arrives.
    /// While a set is open nothing is dropped (keep is nil), because its first repetition is checked at the end.
    mutating func add(_ motion: [Float], _ probability: Float = 1, keep: Int?) {
        active.append(probability)
        var m = Move()
        for i in 0..<6 { m[i] = Double(motion[i]) / (i < 3 ? 0.3 : 1.5) }
        if raw.isEmpty { raw = [m] }
        raw.append(m)
        guard raw.count > 2 else { return }
        frames.append((raw[0] + raw[1] + raw[2]) / 3)
        raw.removeFirst()
        if let keep, frames.count > 2 * keep {
            let old = frames.count - keep
            frames.removeFirst(old)
            active.removeFirst(old)
            first += old
        }
    }

    /// Correlation of the motion between two peaks with the equally long stretch before the first.
    func similar(_ a: Int, _ b: Int, _ points: Int) -> Double {
        alike(cycle(Double(2 * a - b), Double(a), points), cycle(Double(a), Double(b), points))
    }

    private func alike(_ x: [Move], _ y: [Move]) -> Double {
        func dot(_ p: [Move], _ q: [Move]) -> Double { zip(p, q).reduce(0) { $0 + ($1.0 * $1.1).sum() } }
        return dot(x, y) / (dot(x, x) * dot(y, y) + 1e-6).squareRoot()
    }

    /// The mean movement between consecutive peaks.
    func usual(_ peaks: [Double], _ points: Int) -> [SIMD8<Double>] {
        let all = zip(peaks, peaks.dropFirst()).map { cycle($0, $1, points) }
        return (0..<points).map { i in all.reduce(Move()) { $0 + $1[i] } / Double(all.count) }
    }

    /// How much the motion from a to b is like the usual movement.
    func match(_ shape: [SIMD8<Double>], _ a: Double, _ b: Double) -> Double { alike(cycle(a, b, shape.count), shape) }

    /// Mean set probability from frame a to frame b.
    func alive(_ a: Int, _ b: Int) -> Double {
        let part = active[max(0, a - first)...max(0, b - first)]
        return Double(part.reduce(0, +)) / Double(part.count)
    }

    /// The motion from frame a to frame b, minus its mean, at evenly spaced points.
    private func cycle(_ a: Double, _ b: Double, _ points: Int) -> [Move] {
        let last = frames.count - 1
        let y = (0..<points).map { i -> Move in
            let x = min(max(0, a - Double(first) + (b - a) * Double(i) / Double(points - 1)), Double(last))
            let j = max(0, min(Int(x), last - 1))
            return frames[j] + (x - Double(j)) * (frames[min(j + 1, last)] - frames[j])
        }
        let mean = y.reduce(Move(), +) / Double(points)
        return y.map { $0 - mean }
    }
}

/// The peaks of one set, and which of them are repetitions.
///
/// A weak peak that falls on the beat is kept, and a strong one between beats or
/// during setup is dropped. Lifting and lowering often both give a peak, but they
/// move in opposite directions, so they do not follow each other well.
struct Rhythm {
    /// 0.56 to 9.6 seconds per repetition.
    private static let periods = (0..<18).map { log(3.5 * pow(60 / 3.5, Double($0) / 17)) }
    private struct Link { let from: Int; let extra, gap: Double }
    private var peaks: [SetTracker.Peak] = []
    private var odds: [Double] = []
    private var links: [[Link]] = []    // to each peak, from the ones it may follow
    var isEmpty: Bool { peaks.isEmpty }

    mutating func add(_ p: SetTracker.Peak, _ track: Track, _ tuning: SetTracker.Tuning) {
        links.append(peaks.indices.reversed().prefix { p.frame - peaks[$0].frame <= tuning.reach }.reversed().map {
            Link(from: $0, extra: tuning.alike * track.similar(peaks[$0].frame, p.frame, tuning.points),
                 gap: log(Double(p.frame - peaks[$0].frame)))
        })
        peaks.append(p)
        odds.append(p.odds)
    }

    /// The chain of peaks with the most evidence, and that evidence.
    private func steadiest(_ bias: Double, _ steady: Double) -> ([Int], Double) {
        var best = -Double.infinity, pick = [Int]()
        for period in Self.periods {
            var total = odds.map { $0 + bias }, back = [Int](repeating: -1, count: odds.count)
            for b in links.indices {
                var most = 0.0
                for link in links[b] {
                    let r = link.gap - period, value = total[link.from] + link.extra - steady * r * r
                    if value > most { most = value; back[b] = link.from }
                }
                total[b] += most
            }
            let top = total.max()!
            guard top > best else { continue }
            best = top
            pick = []
            var i = total.firstIndex(of: top)!
            while i >= 0 { pick.append(i); i = back[i] }
        }
        return (pick.reversed(), best)
    }

    /// The repetitions, and how convincing they are.
    func pick(_ t: SetTracker.Tuning) -> (peaks: [SetTracker.Peak], evidence: Double) {
        guard !peaks.isEmpty else { return ([], 0) }
        let (first, evidence) = steadiest(t.bias, t.steady)
        // In a set of high peaks a low one is less likely to be a repetition, and the other way round.
        let heights = first.map { odds[$0] }.sorted(), n = heights.count
        let usual = (heights[(n - 1) / 2] + heights[n / 2]) / 2
        return (steadiest(t.bias - t.level * (usual - t.usual), t.steady).0.map { peaks[$0] }, evidence)
    }
}
