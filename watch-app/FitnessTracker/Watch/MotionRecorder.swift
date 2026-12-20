import CoreMotion
import Foundation
import Combine

@MainActor
final class MotionRecorder: ObservableObject {
    @Published private(set) var startedAt: Date?
    @Published private(set) var count: Int?
    @Published var showSummary = false
    private(set) var summary = ""

    private let manager = CMMotionManager()
    private var session: UUID?
    private var csv = ""

    func start(label: String) {
        guard startedAt == nil else { return }
        startedAt = Date()
        guard manager.isDeviceMotionAvailable else { return }

        let id = UUID()
        session = id
        count = 0
        csv = "label,uptime_s,ax_g,ay_g,az_g,gx_rad_s,gy_rad_s,gz_rad_s\n"
        manager.deviceMotionUpdateInterval = 1.0 / 50
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            // Ignore delayed updates from a previous set.
            guard let self, self.session == id else { return }
            guard error == nil, let motion else {
                self.stop(reason: "Motion interrupted. ")
                return
            }
            let a = motion.userAcceleration
            let g = motion.rotationRate
            self.csv += "\(label),\(motion.timestamp),\(a.x),\(a.y),\(a.z),\(g.x),\(g.y),\(g.z)\n"
            self.count = (self.count ?? 0) + 1
        }
    }

    func stop(reason: String = "") {
        guard startedAt != nil else { return }
        startedAt = nil
        manager.stopDeviceMotionUpdates()
        defer {
            session = nil
            count = nil
            csv = ""
            showSummary = true
        }
        guard let session, let count, count > 0 else {
            summary = reason + "No motion samples. Nothing saved."
            return
        }
        do {
            let directory = try FileManager.default.url(
                for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true
            )
            let file = directory.appendingPathComponent("\(session).csv")
            try csv.write(to: file, atomically: true, encoding: .utf8)
            summary = reason + "Saved \(count) samples on this watch."
        } catch {
            summary = "Could not save set. \(error.localizedDescription)"
        }
    }
}
