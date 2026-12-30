import Accelerate
import Foundation

/// Runs the network from ml/src/seamless one 0.16 s frame at a time.
/// Each layer keeps only the past inputs it needs, so the cost per second is
/// constant however long the workout lasts. Weights are exported with batch
/// normalization already folded in. Accelerate does the arithmetic, so debug
/// builds keep up with the sensor too.
final class MotionNet {
    struct Output {
        let active: Float        // probability that a set is under way
        let names: [Float]       // log-probabilities over `MotionNet.names`
        let rep: Float           // spike when a repetition completes
        let features: [Float]    // shared representation, used to learn a person's style
        let motion: [Float]      // mean input of the frame
    }

    private struct Header: Decodable {
        struct Layer: Decodable { let input, output, kernel, stride, dilation: Int }
        let version: Int
        let names: [String]
        let layers: [Layer]
        let blocks: Int
        let center, scale: [Float]
    }

    /// Causal convolution over a ring of past frames.
    private struct Layer {
        let input, output, kernel, stride, dilation: Int
        let weights: [Float]     // kernel × output × input
        let bias: [Float]
        var ring: [Float]
        var head = 0
        var phase = 0

        init(_ h: Header.Layer, weights: [Float], bias: [Float]) {
            input = h.input; output = h.output; kernel = h.kernel; stride = h.stride; dilation = h.dilation
            // The file stores output × kernel × input. Keep one matrix per kernel position.
            var matrices = [Float]()
            matrices.reserveCapacity(weights.count)
            for k in 0..<h.kernel {
                for o in 0..<h.output {
                    let row = (o * h.kernel + k) * h.input
                    matrices += weights[row..<row + h.input]
                }
            }
            self.weights = matrices
            self.bias = bias
            ring = Array(repeating: 0, count: h.input * ((h.kernel - 1) * h.dilation + 1))
        }

        /// Returns nil while a strided layer waits for more input.
        mutating func push(_ x: [Float]) -> [Float]? {
            let length = (kernel - 1) * dilation + 1
            ring.replaceSubrange(head * input..<(head + 1) * input, with: x)
            let newest = head
            head = (head + 1) % length
            phase += 1
            guard phase == stride else { return nil }
            phase = 0
            var y = bias
            var part = [Float](repeating: 0, count: output)
            ring.withUnsafeBufferPointer { r in
                weights.withUnsafeBufferPointer { w in
                    for k in 0..<kernel {
                        let age = (kernel - 1 - k) * dilation
                        let column = r.baseAddress! + ((newest - age + length) % length) * input
                        vDSP_mmul(w.baseAddress! + k * output * input, 1, column, 1, &part, 1,
                                  vDSP_Length(output), 1, vDSP_Length(input))
                        vDSP.add(y, part, result: &y)
                    }
                }
            }
            return y
        }

        mutating func reset() {
            for i in ring.indices { ring[i] = 0 }
            head = 0
            phase = 0
        }
    }

    let names: [String]
    /// Changes with the weights. Features from different models cannot be compared.
    let id: String
    private let center, scale: [Float]
    private let blocks: Int
    private var layers: [Layer]
    private var half: [Float]?
    private var sum = [Float](repeating: 0, count: 6)

    static func bundled() -> MotionNet? {
        guard let url = Bundle.main.url(forResource: "MotionNet", withExtension: "bin"),
              let data = try? Data(contentsOf: url) else { return nil }
        return MotionNet(data)
    }

    /// Layout: UInt32 header length, JSON header, then Float16 weights and biases.
    init?(_ data: Data) {
        guard data.count > 4 else { return nil }
        let size = Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) })
        guard data.count > 4 + size,
              let header = try? JSONDecoder().decode(Header.self, from: data.subdata(in: 4..<(4 + size))),
              header.version == 2, header.center.count == header.scale.count, header.layers.count == 2 + 2 * header.blocks + 3 else { return nil }
        var offset = 4 + size
        func read(_ count: Int) -> [Float]? {
            guard offset + count * 2 <= data.count else { return nil }
            defer { offset += count * 2 }
            return data.withUnsafeBytes { raw in
                (0..<count).map { Float16Bits.float(UInt16(littleEndian: raw.loadUnaligned(fromByteOffset: offset + $0 * 2, as: UInt16.self))) }
            }
        }
        var layers = [Layer]()
        for h in header.layers {
            guard let w = read(h.input * h.output * h.kernel), let b = read(h.output) else { return nil }
            layers.append(Layer(h, weights: w, bias: b))
        }
        guard offset == data.count else { return nil }
        self.layers = layers
        names = header.names
        center = header.center
        scale = header.scale
        id = String(data.reduce(into: UInt64(14695981039346656037)) { $0 = ($0 ^ UInt64($1)) &* 1099511628211 }, radix: 36)
        blocks = header.blocks
    }

    /// Average features of a set on a common scale, ready to compare.
    func normalized(_ sum: [Double], weight: Double) -> [Float] {
        sum.indices.map { (Float(sum[$0] / max(1e-6, weight)) - center[$0]) / scale[$0] }
    }

    func reset() {
        for i in layers.indices { layers[i].reset() }
        half = nil
        sum = Array(repeating: 0, count: 6)
    }

    /// One 50 Hz sample in the canonical wrist frame: total acceleration in g
    /// and rotation in rad/s. Produces an output every eighth sample.
    func add(_ sample: [Float]) -> Output? {
        for i in 0..<6 { sum[i] += sample[i] }
        guard let first = half else { half = sample; return nil }
        half = nil
        var x = [Float](repeating: 0, count: 6)
        for i in 0..<6 { x[i] = (first[i] + sample[i]) / 2 * (i < 3 ? 1 : 1 / 3) }
        for i in 0..<2 {
            guard var y = layers[i].push(x) else { return nil }
            rectify(&y)
            x = y
        }
        for b in 0..<blocks {
            var y = layers[2 + 2 * b].push(x)!
            rectify(&y)
            y = layers[3 + 2 * b].push(y)!
            for i in x.indices { x[i] = max(0, x[i] + y[i]) }
        }
        let n = 2 + 2 * blocks
        let active = layers[n].push(x)![0], kind = layers[n + 1].push(x)!, rep = layers[n + 2].push(x)![0]
        let top = kind.max()!
        let total = log(kind.reduce(Float(0)) { $0 + exp($1 - top) }) + top
        defer { sum = Array(repeating: 0, count: 6) }
        return Output(active: 1 / (1 + exp(-active)), names: kind.map { $0 - total }, rep: 1 / (1 + exp(-rep)),
                      features: x, motion: sum.map { $0 / 8 })
    }

    private func rectify(_ x: inout [Float]) {
        for i in x.indices where x[i] < 0 { x[i] = 0 }
    }
}

/// Float16 is unavailable on Intel hosts, so decode the bits directly.
enum Float16Bits {
    static func float(_ h: UInt16) -> Float {
        let sign: Float = h & 0x8000 == 0 ? 1 : -1
        let exponent = Int(h >> 10) & 31, fraction = Float(h & 1023) / 1024
        if exponent == 0 { return sign * fraction * Float(sign: .plus, exponent: -14, significand: 1) }
        if exponent == 31 { return fraction == 0 ? sign * .infinity : .nan }
        return sign * Float(sign: .plus, exponent: exponent - 15, significand: 1 + fraction)
    }
}
