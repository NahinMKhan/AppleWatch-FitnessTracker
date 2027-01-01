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
        var countDelta = 0      // final log only, never modify the peak sequence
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
        track.add(o.motion, o.active, rep: o.rep, keep: open == nil ? far + 2 * tuning.reach : nil)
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
        let input = V3B.features(kept: checked.peaks, raw: peaks, all: set.rhythm.peaks,
                                 lean: set.lean, track: track, points: tuning.points)
        let fallback = V3B.delta(input)
        set.countDelta = SetRecount.delta(set: set, all: set.rhythm.peaks, v3bFeatures: input,
                                          v3bDelta: fallback, track: track)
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
    private var reps: [Float] = []          // rep spike probability of the same frames
    private var first = 0           // frame number of frames[0]

    /// A frame is the mean of three, so it is complete once the next one arrives.
    /// While a set is open nothing is dropped (keep is nil), because its first repetition is checked at the end.
    mutating func add(_ motion: [Float], _ probability: Float = 1, rep: Float = 0, keep: Int?) {
        active.append(probability)
        reps.append(rep)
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
            reps.removeFirst(old)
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
    fileprivate private(set) var peaks: [SetTracker.Peak] = []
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

/// Correct the logged count by at most one once the set closes. These frozen coefficients
/// were fit on public training recordings. The three output classes are -1, 0 and +1.
/// The watch keeps the live estimates and peak timestamps regardless of this decision.
enum V3B {
    private static let mean: [Double] = [
        2.6694613521443187, 0.08062933347503559, 1.1708040153832044, 0.9919856201582524,
        1.0184423562947151, 1.6435088867492358, -0.20551869930143524, -0.5645868641772133,
        0.8246834863310681, 0.9482136639028877, 0.238530411300808, 0.29644235292767074,
        0.7801806208100308, 0.6578336226031388, 0.17973337187315444, 0.06113710859643798,
        0.06394910121541932, 0.02413797985627748, 0.7218346029436291, 0.09893822393822393,
        0.013513513513513514, 0.07239382239382239, 0.028474903474903474
    ]
    private static let scale: [Double] = [
        0.3847276259521894, 0.1, 0.3334255871041327, 0.10908922184516687,
        0.13604826567864042, 0.46359320532363857, 0.5575345018167532, 0.6371220743359851,
        0.19923709863070155, 0.1, 0.18011214263675304, 0.29786304871616326,
        0.2323798218945936, 0.2659358769284397, 0.29070489408390715, 0.27204659294670824,
        0.12062943374844004, 0.1, 0.7823153313864737, 0.2985790544934102,
        0.11545951007185512, 0.25913887564978405, 0.1663252336448057
    ]
    private static let weights: [[Double]] = [
        [
            -0.15788883708877754, 0.20923075979432254, 0.12163869955289684, 0.11393637327901462,
            -0.052848891361098965, 0.0909918591776468, -0.2297479366372657, -0.2741041133504721,
            -0.6036045782615768, -0.1925562697340055, 0.0795298865528496, -0.6742456505336896,
            -0.16491115941163176, -0.2332119675307796, -0.22874505389642377, -0.0739304573649677,
            -0.08904362364611526, -0.19189989911499392, -0.2531895157156823, -0.10647673888277318,
            -0.0681251353141738, 0.13831665682901, 0.08738962298103382
        ],
        [
            -0.03720473655821392, -0.19355530254824949, 0.044096596462037445, 0.01595856819974904,
            0.013383834224451958, 0.058159729816004535, 0.05964815970066232, 0.02535518316901344,
            0.058430073958458714, 0.06200139874741776, -0.07449452303702363, -0.21603040248021083,
            0.09970464801066645, -0.08113891342750244, -0.024022973266730713, -0.09122861176286293,
            -0.07071798363379243, -0.2756405297837858, 0.04891110597677417, 0.05219598415387996,
            0.17585003301052385, -0.0321436443951623, -0.13535949635688085
        ],
        [
            0.19509357364699165, -0.015675457246072968, -0.16573529601493442, -0.12989494147876385,
            0.03946505713664699, -0.14915158899365125, 0.1700997769366032, 0.24874893018145855,
            0.5451745043031166, 0.13055487098658788, -0.005035363515825833, 0.8902760530138993,
            0.06520651140096521, 0.31435088095828184, 0.25276802716315444, 0.16515906912783057,
            0.1597616072799076, 0.46754042889877945, 0.2042784097389082, 0.05428075472889331,
            -0.10772489769634991, -0.10617301243384776, 0.047969873375847176
        ]
    ]
    private static let bias: [Double] = [-1.2189347180368888, 2.337508793634054, -1.1185740755971674]

    static func rawLogits(_ x: [Double]) -> [Double] {
        var logits = bias
        for i in x.indices {
            let z = min(4.0, max(-4.0, (x[i] - mean[i]) / scale[i]))
            for k in logits.indices { logits[k] += z * weights[k][i] }
        }
        return logits
    }

    static func delta(_ input: [Double]?) -> Int {
        guard let x = input, x.count == mean.count, x.allSatisfy(\.isFinite) else { return 0 }
        let logits = rawLogits(x)
        guard let k = logits.indices.max(by: { logits[$0] < logits[$1] }) else { return 0 }
        let denominator = logits.reduce(0.0) { $0 + exp($1 - logits[k]) }
        return 1.0 / denominator >= 0.55 ? k - 1 : 0
    }

    static func features(kept: [SetTracker.Peak], raw: [SetTracker.Peak], all: [SetTracker.Peak],
                         lean: Int, track: Track, points: Int) -> [Double]? {
        guard kept.count >= 3, points >= 2, !raw.isEmpty else { return nil }
        func median(_ x: [Double]) -> Double {
            let s = x.sorted(), n = s.count
            return (s[(n - 1) / 2] + s[n / 2]) / 2
        }
        let at = kept.map { Double($0.frame) }
        let n = at.count, start = at[0], stop = at[n - 1]
        let gaps = zip(at.dropFirst(), at).map { $0 - $1 }
        guard let largest = gaps.max(), gaps.allSatisfy({ $0 > 0 }) else { return nil }
        let gap = median(gaps)
        let average = gaps.reduce(0.0, +) / Double(gaps.count)
        let variance = gaps.reduce(0.0) { $0 + ($1 - average) * ($1 - average) } / Double(gaps.count)
        let odds = kept.map(\.odds), typical = median(odds)
        let shape = track.usual(Array(at.dropLast()), points)
        func peak(_ target: Double) -> Double {
            var top = 0.0
            for p in all {
                let weight = max(0.0, 1 - abs(Double(p.frame) - target) / (0.5 * gap))
                top = max(top, Double(p.height) * weight)
            }
            return top
        }
        // Keep the 23 features in training order. Use the post-edges chain for all but drop flags.
        return [
            log(gap), variance.squareRoot() / gap, largest / gap, gaps[0] / gap,
            gaps[n - 2] / gap, typical, odds[0] - typical, odds[n - 1] - typical,
            track.v3Activity(start - gap, start), track.v3Activity(at[n - 2], stop),
            track.v3Activity(start - 2 * gap, start - gap), track.v3Activity(stop, stop + gap),
            track.match(shape, start - gap, start), track.match(shape, at[n - 2], stop),
            track.match(shape, start - 2 * gap, start - gap), track.match(shape, stop, stop + gap),
            peak(start - gap), peak(stop + gap), odds.min()!,
            raw[0].frame != kept[0].frame ? 1 : 0, raw[raw.count - 1].frame != kept[n - 1].frame ? 1 : 0,
            lean < 0 ? 1 : 0, lean > 0 ? 1 : 0
        ]
    }
}

extension Track {
    /// Python uses round-to-even and a half-open slice, unlike the stock inclusive alive().
    fileprivate func v3Activity(_ a: Double, _ b: Double) -> Double {
        func bound(_ x: Double) -> Int {
            min(active.count, max(0, Int(x.rounded(.toNearestOrEven)) - first))
        }
        let lo = bound(a), hi = bound(b)
        guard hi > lo else { return 0 }
        return active[lo..<hi].reduce(0.0) { $0 + Double($1) } / Double(hi - lo)
    }

    /// Closed-set prefix for V6 recount. Repeats the last smoothed motion frame at closure.
    func recountWindow(from startFrame: Int) -> (motion: [[Float]], active: [Float], rep: [Float], offset: Int)? {
        let lo = max(first, startFrame)
        let idx = lo - first
        guard idx >= 0, frames.count - idx > 2,
              active.count == frames.count + 1, reps.count == active.count else { return nil }
        var motion = frames[idx..<frames.count].map { m in
            [Float(m[0]), Float(m[1]), Float(m[2]), Float(m[3]), Float(m[4]), Float(m[5])]
        }
        motion.append(motion[motion.count - 1])
        return (motion, Array(active[idx..<active.count]), Array(reps[idx..<reps.count]), lo)
    }
}
