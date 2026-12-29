import Foundation

/// Turns a continuous stream of motion into sets, names and repetitions.
/// Port of ml/src/seamless/decode.py. Nothing here needs a button press.
struct SetTracker {
    struct Tuning {
        var on: Float = 0.8          // smoothed set probability that opens a set
        var off: Float = 0.35
        var smooth: Float = 0.12
        var back = 5.0               // seconds of repetitions recovered when a set opens
        var floor: Float = 0.2       // smallest peak worth considering as a repetition
        var bias = 1.0               // evidence added to each peak
        var steady = 5.0             // penalty for an uneven tempo
        var even: Float = 0.8        // every other peak below this share is a half repetition
        var skip = 1.5               // a gap this many times the usual one may hide a missed peak
        var openReps = 4
        var quiet = 5.0              // seconds without evidence before closing
        var evidence: Float = 0.5
        var few = 2                  // a heavy set may be this short if every repetition is clear
        var clear: Float = 0.7       // smallest peak in such a set
        var again: Float = 0.5       // smallest peak when it repeats the previous exercise
        var sure = 0.6               // probability its name needs
        var other: Int?              // index of the name for unknown exercises
    }

    struct Peak { let frame: Int; let height: Float }

    struct Open {
        var start: Int
        var peaks: [Peak] = []
        var reps: [Int] = []
        var score: [Double]
        var features: [Double]
        var weight = 0.0
        var confirmed = false
    }

    static let hop = 8.0 / 50
    /// 0.56 to 9.6 seconds per repetition.
    private static let periods = (0..<18).map { 3.5 * pow(60 / 3.5, Double($0) / 17) }
    let tuning: Tuning
    private(set) var time = -1
    private(set) var open: Open?
    private(set) var end = 0
    private var previous: Int?      // name of the last set
    private var level: Float = 0
    private var recent: [Peak] = []
    private var before: Float = 0
    private var newest: Float = 0

    init(tuning: Tuning = Tuning()) { self.tuning = tuning }

    /// Height of the previous frame if it was a local maximum.
    private mutating func peak(_ p: Float) -> Float? {
        defer { before = newest; newest = p }
        return newest >= tuning.floor && newest > before && newest >= p ? newest : nil
    }

    /// Chooses the peaks that form the most convincing steady set. A weak peak
    /// that falls on the beat is kept, and a strong one between beats or
    /// during setup is dropped, so an earlier count can still be corrected.
    static func rhythm(_ peaks: [Peak], _ tuning: Tuning) -> [Int] {
        guard !peaks.isEmpty else { return [] }
        let gain = peaks.map { p -> Double in
            let v = Double(p.height)
            return log(v / (1 - v + 1e-4)) + tuning.bias
        }
        var best = -Double.infinity, pick = [Peak]()
        for period in periods {
            var total = gain, back = [Int](repeating: -1, count: peaks.count)
            for b in peaks.indices.dropFirst() {
                var link = 0.0
                for a in 0..<b {
                    let r = log(Double(peaks[b].frame - peaks[a].frame) / period)
                    let value = total[a] - tuning.steady * r * r
                    if value > link { link = value; back[b] = a }
                }
                total[b] += link
            }
            let top = total.max()!
            guard top > best else { continue }
            best = top
            pick = []
            var i = total.firstIndex(of: top)!
            while i >= 0 { pick.append(peaks[i]); i = back[i] }
        }
        pick.reverse()
        // Many movements produce a second, lower peak halfway. It shows as
        // alternation, which real repetitions do not have.
        if pick.count >= 6 {
            let (a, b) = halves(pick, tuning.skip)
            let height = median(a)
            let lower = b.filter { $0.height < height }.count
            if !b.isEmpty && median(b) < tuning.even * height && Double(lower) >= 0.8 * Double(b.count) { pick = a }
        }
        return pick.map(\.frame)
    }

    /// Splits steady peaks into the higher and the lower of two alternating kinds.
    ///
    /// The network sometimes misses a peak, which leaves a long gap. The same kind
    /// may follow itself only across such a gap, so one miss does not swap the two
    /// for the rest of the set.
    private static func halves(_ peaks: [Peak], _ skip: Double) -> (high: [Peak], low: [Peak]) {
        let gaps = zip(peaks.dropFirst(), peaks).map { Double($0.frame - $1.frame) }
        let limit = skip * median(gaps)
        var high = Double(peaks[0].height), low = -high, back = [(high: Bool, low: Bool)]()
        for (p, gap) in zip(peaks.dropFirst(), gaps) {
            let v = Double(p.height), far = gap >= limit
            let stay = (high: far && high > low, low: far && low > high)
            back.append(stay)
            (high, low) = ((stay.high ? high : low) + v, (stay.low ? low : high) - v)
        }
        var kind = high >= low, a = [Peak](), b = [Peak]()
        for i in peaks.indices.reversed() {
            if kind { a.append(peaks[i]) } else { b.append(peaks[i]) }
            if i > 0, !(kind ? back[i - 1].high : back[i - 1].low) { kind.toggle() }
        }
        return (a.reversed(), b.reversed())
    }

    private static func median(_ p: [Peak]) -> Float { median(p.map(\.height)) }

    private static func median<T: BinaryFloatingPoint>(_ values: [T]) -> T {
        let h = values.sorted(), n = h.count
        return (h[(n - 1) / 2] + h[n / 2]) / 2
    }

    /// Returns the set that just finished, if any.
    mutating func add(_ o: MotionNet.Output) -> Open? {
        time += 1
        level += tuning.smooth * (o.active - level)
        let top = peak(o.rep)
        if open == nil && level >= tuning.on {
            // The smoothed probability crosses late, so the first repetitions
            // have often been seen already.
            let start = max(0, time - Int((tuning.back / Self.hop).rounded()))
            open = Open(start: start, peaks: recent.filter { $0.frame >= start },
                        score: Array(repeating: 0, count: o.names.count),
                        features: Array(repeating: 0, count: o.features.count))
            end = time
        }
        guard var set = open else {
            if let top { recent = Array((recent + [Peak(frame: time - 1, height: top)]).suffix(12)) }
            return nil
        }
        if let top {
            set.peaks.append(Peak(frame: time - 1, height: top))
            set.reps = Self.rhythm(set.peaks, tuning)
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
        guard var set = open, set.confirmed || short(set) else { return nil }
        set.confirmed = true
        previous = set.score.indices.max { set.score[$0] < set.score[$1] }
        return set
    }

    /// Whether a set that ended early was a heavy one rather than a stray movement.
    private func short(_ set: Open) -> Bool {
        guard set.reps.count >= tuning.few, set.weight > 0,
              let name = set.score.indices.max(by: { set.score[$0] < set.score[$1] }), name != tuning.other,
              let lowest = set.peaks.filter({ set.reps.contains($0.frame) }).map(\.height).min() else { return false }
        if name == previous { return lowest >= tuning.again }
        let scores = set.score.map { $0 / set.weight }
        let probability = 1 / scores.reduce(0) { $0 + exp($1 - scores[name]) }
        return lowest >= tuning.clear && probability >= tuning.sure
    }
}
