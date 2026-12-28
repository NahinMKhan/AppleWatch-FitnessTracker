import Foundation

/// Compact Extra Trees export from ml/src/recofit.py. Only loaded for Auto Detect.
struct RecoFitModel: Decodable {
    let labels: [String]
    let threshold: Double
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

    func classify(_ samples: ArraySlice<Sample>) -> String? {
        guard samples.count == 300, let first = samples.first, let last = samples.last,
              (5.6...6.4).contains(last.uptime - first.uptime),
              !zip(samples, samples.dropFirst()).contains(where: { $1.uptime - $0.uptime > 0.25 })
        else { return nil }
        let x = features(samples)
        guard x[5] > 0.15, x.allSatisfy({ $0.isFinite }) else { return nil }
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
        if (!confident || labels[best] == "Bicep Curl") && Self.overheadExtension(samples) {
            return "Overhead Tricep Extensions"
        }
        if confident {
            return labels[best]
        }
        return Self.verticalPress(samples) ? "Shoulder Press" : nil
    }
}

struct AutoDetector {
    static let mode = "Auto Detect"
    let model: RecoFitModel
    private var previous: String?
    private(set) var suggestion: String?

    init(model: RecoFitModel) { self.model = model }

    mutating func update(_ samples: [Sample]) {
        guard samples.count >= 300, samples.count.isMultiple(of: 50) else { return }
        let prediction = model.classify(samples.suffix(300))
        // One exercise per set. Ignore isolated guesses and trailing rest.
        if let prediction, previous == prediction { suggestion = prediction }
        previous = prediction
    }
}
