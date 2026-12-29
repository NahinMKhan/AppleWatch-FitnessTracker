import Foundation

/// Converts Core Motion axes to the frame used in training: a left wrist with
/// the crown toward the hand. A right arm is mirrored, so acceleration reflects
/// as a vector and rotation as a pseudovector.
struct WristFrame {
    private let acceleration: SIMD3<Float>
    private let rotation: SIMD3<Float>

    init(rightWrist: Bool = false, turned: Bool = false) {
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
}

/// Everything the watch does with motion, free of UI and Core Motion so the
/// same code can replay recordings in tests.
final class WorkoutEngine {
    struct Live: Equatable {
        var exercise: String?       // nil until the evidence is good enough
        var reps = 0
        var start: Double?
    }

    /// Below this the name is shown as a guess. On a lifter the model never saw, names above
    /// it were right about 94% of the time once it had learned from corrections.
    static let nameThreshold = 0.8
    /// Frames of one set are not independent, so evidence is averaged first.
    static let certainty = 1.0
    private let net: MotionNet
    private let frame: WristFrame
    private var tracker: SetTracker
    private var samples: [Sample] = []
    private var outputTimes: [Double] = []
    private var firstOutput = 0
    var memory: PersonalMemory
    var previous: String?           // last exercise, the most likely next one
    private(set) var live = Live()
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
        samples.append(sample)
        guard let output = net.add(frame.input(sample)) else { return nil }
        outputTimes.append(sample.uptime)
        let closed = tracker.add(output)
        if let open = tracker.open, open.confirmed {
            let best = rank(open).first
            live = Live(exercise: best.flatMap { $0.probability >= Self.nameThreshold ? $0.name : nil },
                        reps: open.reps.count, start: time(open.start))
        } else {
            live = Live()
        }
        let result = closed.map(finish)
        trim()
        return result
    }

    func finish() -> DetectedSet? {
        live = Live()
        return tracker.close().map(finish)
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

    private func finish(_ set: SetTracker.Open) -> DetectedSet {
        let start = time(set.start), end = time(tracker.end)
        return DetectedSet(start: start, end: end, repTimes: set.reps.map(time), guesses: rank(set),
                           evidence: evidence(set),
                           features: normalized(set),
                           samples: samples.filter { $0.uptime >= start && $0.uptime <= end })
    }

    /// Rest is not stored. Keep the open set, or just enough to back-date one.
    private func trim() {
        let keep = tracker.open?.start ?? (tracker.time - 40)
        guard keep - firstOutput > 100 else { return }
        let cut = time(keep) - 3
        samples.removeAll { $0.uptime < cut }
        let drop = keep - firstOutput
        outputTimes.removeFirst(drop)
        firstOutput += drop
    }
}
