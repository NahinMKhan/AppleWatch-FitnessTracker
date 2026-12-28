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
        guard let best = votes.indices.max(by: { votes[$0] < votes[$1] }),
              votes[best] >= threshold * Double(trees.count),
              labels[best] != "Other" else { return nil }
        return labels[best]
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
