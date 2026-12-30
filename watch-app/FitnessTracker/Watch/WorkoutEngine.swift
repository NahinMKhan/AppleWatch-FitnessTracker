import Foundation

/// Converts Core Motion axes to the frame used in training: a left wrist with
/// the crown toward the hand. A right arm is mirrored, so acceleration reflects
/// as a vector and rotation as a pseudovector.
struct WristFrame {
    private let acceleration: SIMD3<Float>
    private let rotation: SIMD3<Float>
    private let rightWrist, turned: Bool

    /// The same watch on the other arm, with its settings unchanged.
    var otherWrist: WristFrame { WristFrame(rightWrist: !rightWrist, turned: turned) }

    init(rightWrist: Bool = false, turned: Bool = false) {
        self.rightWrist = rightWrist
        self.turned = turned
        // Moving the crown to the left turns the case half a circle.
        let turn: SIMD3<Float> = turned ? [-1, -1, 1] : [1, 1, 1]
        acceleration = turn * (rightWrist ? [-1, 1, 1] : [1, 1, 1])
        rotation = turn * (rightWrist ? [1, -1, -1] : [1, 1, 1])
    }

    func input(_ s: Sample) -> [Float] {
        let v = s.values
        let a = acceleration * SIMD3(Float(v[0] + v[6]), Float(v[1] + v[7]), Float(v[2] + v[8]))
        let w = rotation * SIMD3(Float(v[3]), Float(v[4]), Float(v[5]))
        return [a.x, a.y, a.z, w.x, w.y, w.z]
    }
}

/// The network counts samples, not seconds, so it must see 50 Hz whatever Core
/// Motion delivers. Samples that arrive on time pass through unchanged.
struct Steady {
    static let step = 0.0201            // what the watch delivers for a 0.02 s request
    static let bridge = 5.0             // longest gap worth filling, so that a restarted sensor doesn't cost a set
    static let twice = 0.5              // how far back a sample still counts as delivered before
    private var last: (time: Double, x: [Float])?
    private var next = 0.0

    /// Returns the 50 Hz samples up to `time`, or nil after a gap too long to bridge.
    mutating func add(_ time: Double, _ x: [Float]) -> [[Float]]? {
        guard let old = last else {
            last = (time, x)
            next = time + Self.step
            return [x]
        }
        let gap = time - old.time
        if gap <= 0 && gap > -Self.twice { return [] }
        guard (0..<Self.bridge).contains(gap) else {
            last = nil
            return nil
        }
        defer { last = (time, x) }
        if abs(time - next) < 0.0015 { next = time + Self.step; return [x] }
        var out = [[Float]]()
        while next <= time {
            let f = Float((next - old.time) / gap)
            out.append(x.indices.map { old.x[$0] + (x[$0] - old.x[$0]) * f })
            next += Self.step
        }
        return out
    }
}

/// A resting arm hangs far more often than it points up. When calm moments keep saying
/// the opposite, the watch is on the other arm than its settings say.
struct WristCheck {
    static let need = 20                // more calm seconds upside down than hanging
    private var lead = 0, n = 0, sum = SIMD3<Float>(), squares = SIMD3<Float>()
    var otherWrist: Bool { lead <= -Self.need }

    /// Takes the network's 50 Hz input. `level` is how much this looks like a set.
    mutating func add(_ x: [Float], level: Float) {
        let a = SIMD3(x[0], x[1], x[2])
        n += 1
        sum += a
        squares += a * a
        guard n == 50 else { return }
        let mean = sum / 50, spread = squares / 50 - mean * mean
        if spread.max() < 0.04 && level < 0.2 && abs(mean.x) > 0.8 {
            lead = min(Self.need / 2, max(-2 * Self.need, lead + (mean.x > 0 ? 1 : -1)))
        }
        (n, sum, squares) = (0, .zero, .zero)
    }
}

struct Guess: Codable, Equatable {
    let name: String
    let probability: Double
}

/// A set found without any button press.
struct DetectedSet: Codable {
    let start, end: Double          // system uptime
    let repTimes: [Double]
    let guesses: [Guess]            // most likely first
    let evidence: [Double]          // the network's own score for each name
    let features: [Float]
    let samples: [Sample]
    var doubt: Bool?                // ask, although the first guess scores well
    var lean: Int?                  // -1 or 1 when there may be one repetition fewer or more
}

/// Everything the watch does with motion, free of UI and Core Motion so the
/// same code can replay recordings in tests.
final class WorkoutEngine {
    struct Live: Equatable {
        var exercise: String?       // nil until the evidence is good enough
        var reps = 0
        var start: Double?
        var sensing = false         // movement looks like a set, but not enough repetitions yet
        var otherWrist = false      // the watch seems to be on the other arm
        var otherArm = false        // the last set goes on with the other arm
        var otherArmEnd: Double?    // when that arm was done
    }

    /// Below this the name is shown as a guess. On a lifter the model never saw, names above
    /// it were right about 94% of the time once it had learned from corrections.
    static let nameThreshold = 0.8
    /// Frames of one set are not independent, so evidence is averaged first.
    static let certainty = 1.0
    private let net: MotionNet
    private var frame: WristFrame
    private var wrist = WristCheck()
    private var tracker: SetTracker
    private var steady = Steady()
    private var other = OtherArm()
    private var otherArmEnd: Double?
    private var last: (name: String, shape: OtherArm.Shape)?      // the last set, if it may have been done with one arm
    private var samples: [Sample] = []
    private var outputTimes: [Double] = []
    private var firstOutput = 0
    var memory: PersonalMemory
    var previous: String?           // last exercise, the most likely next one
    private(set) var live = Live()
    private var most: (active: Float, peak: Float) = (0, 0)
    var storedSamples: Int { samples.count }

    init(net: MotionNet, frame: WristFrame, memory: PersonalMemory = PersonalMemory(), tuning: SetTracker.Tuning = .init()) {
        net.reset()
        self.net = net
        self.frame = frame
        self.memory = memory.matching(net.id)
        var tuning = tuning
        tuning.other = net.names.firstIndex(of: "Other")
        tracker = SetTracker(tuning: tuning)
    }

    /// Returns a set once the wrist has been quiet long enough to be resting.
    func add(_ sample: Sample) -> DetectedSet? {
        // One value that is not a number would silence the tracker for the rest of the workout.
        guard sample.uptime.isFinite, sample.values.allSatisfy(\.isFinite) else { return nil }
        guard let input = steady.add(sample.uptime, frame.input(sample)) else {
            // After a long gap, the network's memory of what came before no longer fits.
            let set = finish()
            forgetMotion()
            samples.append(sample)
            return set
        }
        samples.append(sample)
        var result: DetectedSet?
        for (i, x) in input.enumerated() {
            let ago = Double(input.count - 1 - i) * Steady.step
            if let set = step(x, at: sample.uptime - ago) { result = set }
        }
        return result
    }

    /// Highest set probability and repetition peak since the last call, for the diary.
    func takeMost() -> (active: Float, peak: Float) { defer { most = (0, 0) }; return most }

    /// Someone else is wearing the watch, or it moved to the other arm.
    func switchWrist() {
        frame = frame.otherWrist
        wrist = WristCheck()
        live.otherWrist = false
        forgetMotion()
    }

    private func forgetMotion() {
        net.reset()
        other.clear()
        last = nil
    }

    private func step(_ x: [Float], at time: Double) -> DetectedSet? {
        wrist.add(x, level: tracker.level)
        guard let output = net.add(x) else { return nil }
        most = (max(most.active, output.active), max(most.peak, output.rep))
        outputTimes.append(time)
        if other.add(output) == .stopped { otherArmEnd = self.time(other.end) }
        let result = tracker.add(output).flatMap(finish)
        live = Live(sensing: tracker.open != nil, otherWrist: wrist.otherWrist, otherArm: other.working, otherArmEnd: otherArmEnd)
        if let open = tracker.open, open.confirmed {
            let best = rank(open).first
            live.exercise = best.flatMap { $0.probability >= Self.nameThreshold ? $0.name : nil }
            live.reps = open.reps.count
            live.start = self.time(open.start)
        }
        trim()
        return result
    }

    func finish() -> DetectedSet? {
        live = Live()
        return tracker.interrupt().flatMap(finish)
    }

    /// The next set stands on its own, whatever it looks like.
    func forgetLast() {
        last = nil
        other.clear()
    }

    /// Summary of one labelled set, for teaching from Data Collection.
    static func features(of samples: [Sample], net: MotionNet, frame: WristFrame) -> [Float]? {
        net.reset()
        var sum = [Double](), weight = 0.0
        for s in samples {
            guard let o = net.add(frame.input(s)), o.active > 0.5 else { continue }
            if sum.isEmpty { sum = Array(repeating: 0, count: o.features.count) }
            for i in sum.indices { sum[i] += Double(o.active * o.features[i]) }
            weight += Double(o.active)
        }
        // About seven seconds of recognizable exercise.
        return weight * SetTracker.hop >= 7 ? net.normalized(sum, weight: weight) : nil
    }

    private func time(_ index: Int) -> Double {
        outputTimes[min(max(0, index - firstOutput), outputTimes.count - 1)]
    }

    private func rank(_ set: SetTracker.Open) -> [Guess] {
        memory.rank(score: evidence(set), features: normalized(set), names: net.names, previous: previous)
    }

    private func evidence(_ set: SetTracker.Open) -> [Double] {
        set.score.map { $0 / max(1e-6, set.weight) * Self.certainty }
    }

    private func normalized(_ set: SetTracker.Open) -> [Float] {
        net.normalized(set.features, weight: set.weight)
    }

    /// Nil when the set was only the other arm repeating the one before.
    private func finish(_ set: SetTracker.Open) -> DetectedSet? {
        let start = time(set.start), end = time(tracker.end), guesses = rank(set), evidence = evidence(set), features = normalized(set)
        let name = guesses.first?.name ?? "", probability = guesses.first?.probability ?? 0
        if let last, other.repeats(last.shape, set.reps), name == last.name || probability < Self.nameThreshold
            && guesses.contains(where: { $0.name == last.name && $0.probability >= 0.2 }) {
            otherArmEnd = end
            other.clear()
            return nil
        }
        otherArmEnd = nil
        last = set.reps.count >= OtherArm.least && Exercises.otherArm(name) ? (name, other.shape(set.reps)) : nil
        if last == nil { other.clear() } else if other.begin(set.reps) == .stopped { otherArmEnd = time(other.end) }
        return DetectedSet(start: start, end: end, repTimes: set.reps.map(time), guesses: guesses, evidence: evidence, features: features,
                           samples: samples.filter { $0.uptime >= start && $0.uptime <= end },
                           doubt: memory.doubts(guesses, score: evidence, features: features, names: net.names, previous: previous),
                           lean: set.lean)
    }

    /// Rest is not stored. Keep the open set, or just enough to back-date one.
    private func trim() {
        let keep = tracker.oldest
        guard keep - firstOutput > 100 else { return }
        let cut = time(keep) - 3
        samples.removeAll { $0.uptime < cut }
        let drop = keep - firstOutput
        outputTimes.removeFirst(drop)
        firstOutput += drop
    }
}
