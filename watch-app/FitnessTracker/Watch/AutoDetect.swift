import Foundation

/// Compact Extra Trees export from ml/src/recofit.py. Only loaded for Auto Detect.
struct RecoFitModel: Decodable {
    let labels: [String]
    let threshold: Double
    let expanded: MotionNetwork?
    let trees: [[[Double]]]

    static let bundled: RecoFitModel? = {
        guard let url = Bundle.main.url(forResource: "RecoFit", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }()

    private typealias Vector = SIMD3<Double>

    private func norm(_ v: Vector) -> Double {
        (v * v).sum().squareRoot()
    }

    func features(_ samples: ArraySlice<Sample>) -> [Double] {
        // RecoFit uses total acceleration in g and gyro converted to radians/s.
        let a = samples.map { s -> Vector in
            let v = s.values
            return Vector(v[0]+v[6], v[1]+v[7], v[2]+v[8])
        }
        let w = samples.map { Vector($0.values[3], $0.values[4], $0.values[5]) }
        var result = [Double]()
        func summarize(_ values: [Double]) {
            let sorted = values.sorted()
            let n = Double(values.count)
            let mean = values.reduce(0, +) / n
            let variance = values.reduce(0.0) { $0 + ($1-mean)*($1-mean) } / n
            result += [mean, variance.squareRoot()]
            for p in [0.1, 0.5, 0.9] { result.append(sorted[Int(p*n)]) }
        }
        summarize(a.map(norm))
        summarize(w.map(norm))
        summarize(zip(a, w).map { abs(($0 * $1).sum()) })
        for signal in [a, w] {
            for lag in [5, 25, 50] {
                summarize(zip(signal.dropFirst(lag), signal).map { norm($0 - $1) })
            }
        }
        return result
    }

    // Watch-only fallback for presses where the forearm stays almost upright.
    // A fixed mounting direction is not assumed. Require several rhythmic
    // reversals and reject movement with substantial sideways acceleration.
    static func verticalPress(_ samples: ArraySlice<Sample>) -> Bool {
        guard samples.count == 300 else { return false }
        var upright = 0
        var totalEnergy = 0.0
        var verticalEnergy = 0.0
        var vertical = [Double]()
        for sample in samples {
            let v = sample.values
            if abs(v[6]) >= 0.7 { upright += 1 }
            let projection = v[0]*v[6] + v[1]*v[7] + v[2]*v[8]
            vertical.append(projection)
            verticalEnergy += projection * projection
            totalEnergy += v[0]*v[0] + v[1]*v[1] + v[2]*v[2]
        }
        guard upright >= 270, verticalEnergy >= 0.62 * totalEnergy else { return false }

        // Smooth over 180 ms, then test periods of 0.9 to 2.9 seconds.
        var signal = (8..<vertical.count).map { vertical[($0-8)...$0].reduce(0, +) / 9 }
        let mean = signal.reduce(0, +) / Double(signal.count)
        signal = signal.map { $0 - mean }
        guard signal.reduce(0, { $0 + $1*$1 }) > 0.10 * 0.10 * Double(signal.count) else { return false }
        func correlation(_ lag: Int) -> Double {
            var cross = 0.0, left = 0.0, right = 0.0
            for i in lag..<signal.count {
                let a = signal[i], b = signal[i-lag]
                cross += a*b
                left += a*a
                right += b*b
            }
            return cross / max(1e-9, (left*right).squareRoot())
        }
        return stride(from: 46, through: 144, by: 2).contains { lag in
            correlation(lag) > 0.68 && correlation(lag / 2) < -0.55
        }
    }

    // The forest uses rotation-invariant features. For ambiguous elbow motion,
    // check the watch axes for repeated bends from upright to near horizontal
    // with rotation mainly around the normal to the watch face.
    static func overheadExtension(_ samples: ArraySlice<Sample>) -> Bool {
        guard samples.count == 300 else { return false }
        var rotation = SIMD3<Double>.zero
        var direction = 0.0
        var bent = false
        var bends = 0
        var returns = 0
        var lastTransition: Double?
        for sample in samples {
            let v = sample.values
            let gyro = SIMD3(v[3], v[4], v[5])
            rotation += gyro * gyro
            let x = v[6]
            if direction == 0 {
                if abs(x) >= 0.85 { direction = x.sign == .minus ? -1 : 1 }
                continue
            }
            // A full swing well past horizontal is more typical of a curl.
            if direction * x < -0.45 { return false }
            if let lastTransition, sample.uptime - lastTransition < 0.20 { continue }
            if !bent && abs(x) <= 0.32 && abs(v[7]) >= 0.75 {
                bent = true
                bends += 1
                lastTransition = sample.uptime
            } else if bent && direction * x >= 0.83 {
                bent = false
                returns += 1
                lastTransition = sample.uptime
            }
        }
        return bends >= 2 && returns >= 2 && rotation.z > 0.55 * rotation.sum()
    }

    func classify(_ samples: ArraySlice<Sample>, library: ExerciseLibrary = ExerciseLibrary()) -> String? {
        guard samples.count == 300, let first = samples.first, let last = samples.last,
              (5.6...6.4).contains(last.uptime - first.uptime),
              !zip(samples, samples.dropFirst()).contains(where: { $1.uptime - $0.uptime > 0.25 })
        else { return nil }
        let x = features(samples)
        guard x.allSatisfy({ $0.isFinite }), x[5] > 0.04 || x[1] > 0.025 else { return nil }
        let input = expanded?.normalize(x) ?? []
        if let learned = library.match(input) { return learned }
        let candidate = expanded?.predict(input)
        if x[5] <= 0.15 { return candidate }
        if Self.overheadExtension(samples) { return "Overhead Tricep Extensions" }
        if Self.verticalPress(samples) { return "Shoulder Press" }
        if let candidate, !labels.contains(candidate) { return candidate }
        var votes = Array(repeating: 0.0, count: labels.count)
        for tree in trees {
            var node = tree[0]
            while node[0] >= 0 {
                let left = Double(Float(x[Int(node[0])])) <= node[1]
                node = tree[Int(node[left ? 2 : 3])]
            }
            for i in labels.indices { votes[i] += node[i+1] }
        }
        guard let best = votes.indices.max(by: { votes[$0] < votes[$1] }) else { return nil }
        let confident = labels[best] != "Other" && votes[best] >= threshold * Double(trees.count)
        return confident ? labels[best] : candidate
    }
}

struct AutoDetector {
    static let mode = "Auto Detect"
    let model: RecoFitModel
    private var matches = 0
    private var previous: String?
    private(set) var suggestion: String?

    let library: ExerciseLibrary

    init(model: RecoFitModel, library: ExerciseLibrary = ExerciseLibrary()) {
        self.model = model
        self.library = library
    }

    mutating func update(_ samples: [Sample]) {
        guard samples.count >= 300, samples.count.isMultiple(of: 50) else { return }
        let prediction = model.classify(samples.suffix(300), library: library)
        // One exercise per set. Ignore isolated guesses and trailing rest.
        matches = previous == prediction ? matches + 1 : 1
        if let prediction, matches >= (RepCounters.additional.contains(prediction) ? 4 : 2) {
            suggestion = prediction
        }
        previous = prediction
    }
}

struct MotionNetwork: Decodable {
    struct Layer: Decodable {
        let weights: [[Double]]
        let bias: [Double]
    }
    let mean, scale: [Double]
    let labels: [String]
    let layers: [Layer]

    func normalize(_ x: [Double]) -> [Double] {
        x.indices.map { (log1p(x[$0]) - mean[$0]) / scale[$0] }
    }

    func predict(_ input: [Double]) -> String? {
        var values = input
        for (i, layer) in layers.enumerated() {
            values = layer.weights.enumerated().map { j, row in
                var sum = layer.bias[j]
                for k in row.indices { sum += row[k] * values[k] }
                return i == layers.count - 1 ? sum : max(0, sum)
            }
        }
        guard let best = values.indices.max(by: { values[$0] < values[$1] }),
              labels[best] != "Other" else { return nil }
        let confidence = 1 / values.reduce(0.0) { $0 + exp($1 - values[best]) }
        return confidence >= 0.60 ? labels[best] : nil
    }
}

// Keep only recent, explicitly confirmed set summaries in the participant profile.
struct ExerciseLibrary: Codable {
    var names: [String] = []
    var examples: [String: [[Double]]] = [:]

    var errors: [String: [[String: Int]]] = [:]

    var profiles: [String: String] {
        var result = [String: String]()
        for name in Set(names + Array(examples.keys)) {
            if let history = errors[name], !history.isEmpty {
                func cost(_ profile: String) -> Int {
                    history.reduce(0) { $0 + ($1[profile] ?? 100) }
                }
                result[name] = RepCounters.additional.min { cost($0) < cost($1) }
            } else if names.contains(name) {
                result[name] = "Dumbbell Rows"
            }
        }
        return result
    }

    mutating func calibrate(_ name: String, samples: [Sample], reps: Int) {
        guard reps > 0, RepCounters()[name] == nil else { return }
        var counters = RepCounters()
        for sample in samples { counters.add(sample) }
        let error = Dictionary(uniqueKeysWithValues: RepCounters.additional.map {
            ($0, abs((counters[$0] ?? 0) - reps))
        })
        errors[name] = Array(((errors[name] ?? []) + [error]).suffix(6))
    }

    mutating func teach(_ name: String, samples: [Sample], model: RecoFitModel) -> Bool {
        guard let network = model.expanded, samples.count >= 350 else { return false }
        var vectors = [[Double]]()
        let step = max(100, samples.count / 16)
        for end in stride(from: 300, through: samples.count, by: step) {
            let x = model.features(samples[(end-300)..<end])
            if x.allSatisfy({ $0.isFinite }), x[5] > 0.04 || x[1] > 0.025 {
                vectors.append(network.normalize(x))
            }
        }
        guard let first = vectors.first else { return false }
        let center = first.indices.map { i in vectors.reduce(0) { $0 + $1[i] } / Double(vectors.count) }
        examples[name] = Array(((examples[name] ?? []) + [center]).suffix(6))
        return true
    }

    func match(_ x: [Double]) -> String? {
        guard !x.isEmpty else { return nil }
        var best = Double.infinity, second = Double.infinity
        var label: String?
        for (name, sets) in examples where sets.count >= 2 {
            let distances = sets.filter { $0.count == x.count }.map { vector -> Double in
                var sum = 0.0
                for i in x.indices { let d = x[i] - vector[i]; sum += d*d }
                return sqrt(sum / Double(x.count))
            }.sorted()
            guard distances.count >= 2 else { continue }
            let score = (distances[0] + distances[1]) / 2
            if score < best {
                second = best
                best = score
                label = name
            } else { second = min(second, score) }
        }
        return best < 0.48 && second - best > 0.10 ? label : nil
    }
}
