import Foundation
import WatchKit

/// One short line per minute and per event, so a workout that went wrong can be
/// explained afterwards. It holds no motion.
@MainActor
final class WorkoutDiary {
    private struct Line: Encodable {
        var time = Date()
        var event: String?
        var session: String?
        var seconds: Double?
        var motion: MotionHealth?
        var active, peak: Float?             // highest since the last line
        var battery: Float?
        var lowPower: Bool?
        var app: Int?
    }

    private let url: URL
    private let queue = DispatchQueue(label: "diary", qos: .utility)
    private let coder: JSONEncoder = { let c = JSONEncoder(); c.dateEncodingStrategy = .iso8601; return c }()

    init(_ url: URL) {
        self.url = url
        // The watch locks when it leaves the wrist, and that is when this matters.
        FileManager.default.createFile(atPath: url.path, contents: nil,
                                       attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        WKInterfaceDevice.current().isBatteryMonitoringEnabled = true
    }

    func event(_ text: String, session: String? = nil) { write(Line(event: text, session: session)) }

    func minute(_ motion: MotionHealth, seconds: Double, most: (active: Float, peak: Float)?, session: String?) {
        write(Line(session: session, seconds: seconds.rounded(), motion: motion, active: most?.active, peak: most?.peak,
                   battery: WKInterfaceDevice.current().batteryLevel, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                   app: WKApplication.shared().applicationState.rawValue))
    }

    private func write(_ line: Line) {
        guard var data = try? coder.encode(line) else { return }
        data.append(10)
        queue.async { [url] in
            guard let file = try? FileHandle(forWritingTo: url) else { return }
            defer { try? file.close() }
            _ = try? file.seekToEnd()
            try? file.write(contentsOf: data)
        }
    }
}
