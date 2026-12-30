import Compression
import Foundation

/// The whole workout's motion in a few megabytes, so a set the watch missed can be found later.
///
/// File: "WMO1", UInt32 length + JSON `Header`, then blocks. Each block is
/// Float64 first and last uptime, UInt16 samples, UInt16 zero, UInt32 bytes, then the
/// LZFSE-compressed columns: Int16 differences, low bytes first. A crash loses one block at most.
struct MotionArchive {
    struct Header: Codable {
        var workout: UUID, person: UUID
        var start: Date, uptime: Double      // the same instant on both clocks
        var rightWrist: Bool, crownLeft: Bool
        var model: String
    }

    /// Total motion needs acceleration and rotation. Gravity is kept so CSV files can be made again.
    static let scale: [Double] = [2048, 2048, 2048, 900, 900, 900, 16384, 16384, 16384]
    static let block = 500                   // 10 seconds
    private static let magic = Data("WMO1".utf8)

    static func begin(_ h: Header) throws -> Data {
        let json = try JSONEncoder().encode(h)
        return magic + bytes(UInt32(json.count)) + json
    }

    static func encode(_ samples: [Sample]) -> Data {
        guard let first = samples.first, let last = samples.last else { return Data() }
        var low = [UInt8](), high = [UInt8]()
        for c in scale.indices {
            var before: Int16 = 0
            for s in samples {
                let v = s.values[c] * scale[c]
                let q = v.isFinite ? Int16(max(-32767, min(32767, v.rounded()))) : Int16.min   // marks a bad value
                let d = UInt16(bitPattern: q &- before)
                before = q
                low.append(UInt8(d & 255)); high.append(UInt8(d >> 8))
            }
        }
        let raw = Data(low + high)
        let packed = (try? (raw as NSData).compressed(using: .lzfse) as Data) ?? raw
        return bytes(first.uptime.bitPattern) + bytes(last.uptime.bitPattern) + bytes(UInt16(samples.count))
            + bytes(UInt16(0)) + bytes(UInt32(packed.count)) + packed
    }

    /// Reads as much as is intact. A block cut short by a crash is dropped.
    static func decode(_ file: Data) -> (Header, [Sample])? {
        let d = Data(file)
        func read<T: FixedWidthInteger>(_ at: Int, _: T.Type) -> T? {
            guard at + MemoryLayout<T>.size <= d.count else { return nil }
            return d.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: at, as: T.self)) }
        }
        guard d.prefix(4) == magic, let n = read(4, UInt32.self), 8 + Int(n) <= d.count,
              let header = try? JSONDecoder().decode(Header.self, from: d.subdata(in: 8..<8 + Int(n))) else { return nil }
        var at = 8 + Int(n), out = [Sample]()
        while let a = read(at, UInt64.self), let b = read(at + 8, UInt64.self), let count = read(at + 16, UInt16.self).map(Int.init),
              let size = read(at + 20, UInt32.self).map(Int.init), at + 24 + size <= d.count {
            let packed = d.subdata(in: at + 24..<at + 24 + size)
            at += 24 + size
            guard count > 0, let raw = try? (packed as NSData).decompressed(using: .lzfse) as Data,
                  raw.count == count * scale.count * 2 else { continue }
            let t0 = Double(bitPattern: a), t1 = Double(bitPattern: b), half = raw.count / 2
            var values = [[Double]](repeating: [Double](repeating: 0, count: 13), count: count)
            for c in scale.indices {
                var q: Int16 = 0
                for i in 0..<count {
                    let k = c * count + i
                    q = q &+ Int16(bitPattern: UInt16(raw[k]) | UInt16(raw[half + k]) << 8)
                    values[i][c] = q == .min ? .nan : Double(q) / scale[c]
                }
            }
            for i in 0..<count {
                out.append(Sample(uptime: count == 1 ? t0 : t0 + (t1 - t0) * Double(i) / Double(count - 1), values: values[i]))
            }
        }
        return (header, out)
    }

    private static func bytes<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
}

/// Appends blocks on its own queue. Failing to write never disturbs tracking.
final class ArchiveWriter: @unchecked Sendable {
    let url: URL
    private let queue = DispatchQueue(label: "archive", qos: .utility)
    private var file: FileHandle?
    private let lock = NSLock()
    private var waiting: [Sample] = []

    init?(url: URL, header: MotionArchive.Header) {
        self.url = url
        do {
            // The watch locks when it leaves the wrist. The file has to stay writable.
            #if os(macOS)
            let options: Data.WritingOptions = []
            #else
            let options: Data.WritingOptions = [.completeFileProtectionUntilFirstUserAuthentication]
            #endif
            try MotionArchive.begin(header).write(to: url, options: options)
            file = try FileHandle(forWritingTo: url)
            try file?.seekToEnd()
        } catch { return nil }
    }

    func add(_ s: Sample) {
        lock.lock()
        defer { lock.unlock() }
        // A long gap starts a new block, because times inside one are spread evenly.
        if let last = waiting.last, !(0..<0.5).contains(s.uptime - last.uptime) { write() }
        waiting.append(s)
        if waiting.count == MotionArchive.block { write() }
    }

    private func write() {
        guard !waiting.isEmpty else { return }
        let part = waiting
        waiting = []
        queue.async { [self] in try? file?.write(contentsOf: MotionArchive.encode(part)) }
    }

    func close() async {
        lock.withLock { write() }
        await withCheckedContinuation { c in queue.async { [self] in try? file?.close(); file = nil; c.resume() } }
    }
}
