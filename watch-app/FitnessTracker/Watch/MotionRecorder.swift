import CoreMotion
import Foundation
import Combine

@MainActor
final class MotionRecorder: ObservableObject {
    @Published private(set) var workout: Workout
    @Published private(set) var participants: [UUID]
    @Published private(set) var startedAt: Date?
    @Published private(set) var count: Int?
    @Published private(set) var pending: Recording?
    @Published private(set) var saving = false
    @Published var message: String?
    @Published var review = Review() {
        didSet {
            if pending != nil { persistReview() }
        }
    }

    private let manager = CMMotionManager()
    private var active: Recording?
    private let draftURL = URL.applicationSupportDirectory.appendingPathComponent("pending.json")
    private var unreadableDraft = false
    private let defaults = UserDefaults.standard

    init() {
        let decoder = JSONDecoder()
        let current = defaults.data(forKey: "workout").flatMap { try? decoder.decode(Workout.self, from: $0) } ?? Workout()
        workout = current
        participants = defaults.data(forKey: "participants").flatMap { try? decoder.decode([UUID].self, from: $0) } ?? [current.participant]
        persistWorkout()
        if FileManager.default.fileExists(atPath: draftURL.path) {
            do {
                let saved = try decoder.decode(Recording.self, from: Data(contentsOf: draftURL))
                if FileManager.default.fileExists(atPath: RecordingFiles.url(saved.id).path) {
                    try finish(saved)
                } else {
                    pending = saved
                    review = saved.review
                }
            } catch is DecodingError {
                // Preserve an incompatible draft for recovery without overwriting it on the next set.
                let backup = draftURL.deletingLastPathComponent().appendingPathComponent("unreadable-\(UUID()).json")
                do {
                    try FileManager.default.moveItem(at: draftURL, to: backup)
                    message = "An unreadable draft was archived on this watch."
                } catch {
                    unreadableDraft = true
                    message = error.localizedDescription
                }
            } catch {
                unreadableDraft = true
                message = "Could not recover the last set. \(error.localizedDescription)"
            }
        }
    }

    private func persistWorkout() {
        defaults.set(try? JSONEncoder().encode(workout), forKey: "workout")
        defaults.set(try? JSONEncoder().encode(participants), forKey: "participants")
    }

    func newWorkout(for participant: UUID) {
        if !participants.contains(participant) { participants.append(participant) }
        workout = Workout(participant: participant)
        persistWorkout()
    }

    private func key(_ exercise: String) -> String {
        "load.\(workout.participant).\(exercise)"
    }

    func load(for exercise: String) -> Load? {
        defaults.data(forKey: key(exercise)).flatMap { try? JSONDecoder().decode(Load.self, from: $0).pounds }
    }

    func remember(_ load: Load, for exercise: String) {
        objectWillChange.send()
        defaults.set(try? JSONEncoder().encode(load.pounds), forKey: key(exercise))
    }

    func start(exercise: String, load: Load?, heartRate: Bool) {
        guard active == nil, pending == nil else { return }
        guard !unreadableDraft else {
            message = "Previous set is unavailable. Unlock the watch and reopen the app to retry."
            return
        }
        let recording = Recording(workout: workout, exercise: exercise, load: load?.pounds, includeHeartRate: heartRate)
        active = recording
        startedAt = recording.start
        guard manager.isDeviceMotionAvailable else { return }
        count = 0
        let id = recording.id
        manager.deviceMotionUpdateInterval = 1.0 / 50
        manager.startDeviceMotionUpdates(to: .main) { [weak self] motion, error in
            guard let self, self.active?.id == id else { return }
            guard error == nil, let motion else {
                self.stop(trigger: "motion_error")
                return
            }
            guard motion.timestamp >= recording.startUptime else { return }
            let a = motion.userAcceleration
            let g = motion.rotationRate
            let gravity = motion.gravity
            let q = motion.attitude.quaternion
            self.active?.samples.append(Sample(uptime: motion.timestamp, values: [
                a.x, a.y, a.z, g.x, g.y, g.z, gravity.x, gravity.y, gravity.z, q.x, q.y, q.z, q.w
            ]))
            self.count = self.active?.samples.count
        }
    }

    func stop(trigger: String = "manual") {
        guard var recording = active else { return }
        manager.stopDeviceMotionUpdates()
        recording.end = Date()
        recording.trigger = trigger
        active = nil
        startedAt = nil
        count = nil
        guard !recording.samples.isEmpty else {
            message = "No motion samples. Nothing saved."
            return
        }
        review = Review()
        pending = recording
        persistReview()
        if recording.load == nil { Task { await save() } }
    }

    private func persistReview() {
        pending?.review = review
        do {
            try FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
            try JSONEncoder().encode(pending).write(to: draftURL, options: .atomic)
            RecordingFiles.excludeFromBackup(draftURL)
        } catch {
            message = "Keep this app open until you save the set. \(error.localizedDescription)"
        }
    }

    func save() async {
        guard !saving, let recording = pending, recording.load == nil || recording.review.complete else { return }
        saving = true
        defer { saving = false }
        do {
            let pulses = await HeartRate.samples(for: recording)
            try await Task.detached {
                let url = RecordingFiles.url(recording.id)
                try recording.csv(pulses: pulses).write(to: url, atomically: true, encoding: .utf8)
                RecordingFiles.excludeFromBackup(url)
            }.value
            try finish(recording)
            RecordingSync.shared.sendPending()
            message = "Saved \(recording.samples.count) samples on this watch."
        } catch {
            message = "Could not finish saving. Try again. \(error.localizedDescription)"
        }
    }

    private func finish(_ set: Recording) throws {
        workout.finish(set)
        persistWorkout()
        try discard()
    }

    func discard() throws {
        if FileManager.default.fileExists(atPath: draftURL.path) {
            try FileManager.default.removeItem(at: draftURL)
        }
        pending = nil
    }
}
