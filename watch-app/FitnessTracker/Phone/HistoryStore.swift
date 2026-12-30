import Combine
import Foundation

/// Keeps the workout history on disk and in step with recordings from the watch.
/// The history is small and backed up. Raw motion files are large and are not.
@MainActor
final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()

    @Published private(set) var history = History()
    @Published private(set) var workouts: [WorkoutEntry] = []
    @Published var error: String?
    @Published private(set) var workoutReady: UUID?
    private var completionDate: Date?
    /// Only matters when several people share the watch.
    @Published var person: String? { didSet { refresh() } }

    private let url: URL

    private init(url: URL = URL.applicationSupportDirectory.appendingPathComponent("history.json"),
                 initialHistory: History? = nil) {
        self.url = url
        if let initialHistory {
            history = initialHistory
            refresh()
            return
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                history = try JSONDecoder().decode(History.self, from: Data(contentsOf: url))
            }
        } catch {
            // Never overwrite a history that could not be read.
            let backup = url.deletingLastPathComponent().appendingPathComponent("history-\(UUID()).json")
            try? FileManager.default.moveItem(at: url, to: backup)
            self.error = "Your history could not be read. A copy was kept and it was rebuilt from recordings."
        }
        refresh()
        importRecordings()
    }

    #if DEBUG
    static func preview(history: History) -> HistoryStore {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
            .appendingPathComponent("history.json")
        return HistoryStore(url: url, initialHistory: history)
    }
    #endif

    private func refresh() { workouts = history.workouts(person: person) }

    private func save() {
        refresh()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(history).write(to: url, options: .atomic)
        } catch { self.error = "Could not save your history. \(error.localizedDescription)" }
    }

    /// Reads the details of recordings that are not in the history yet.
    func importRecordings() {
        let known = history
        Task {
            let (found, completions) = await Task.detached {
                let files = (try? RecordingFiles.all()) ?? []
                let recordings: [SetEntry] = files.compactMap { file in
                    guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !known.knows(id),
                          let reader = try? FileHandle(forReadingFrom: file) else { return nil }
                    defer { try? reader.close() }
                    let head = (try? reader.read(upToCount: 4096)) ?? Data()
                    return SetEntry(csv: String(decoding: head, as: UTF8.self))
                }
                let cutoff = Date().addingTimeInterval(-86400)
                let summaries = ((try? RecordingFiles.pending()) ?? []).filter { $0.pathExtension == "summary" }
                let completions: [WorkoutCompletion] = summaries.compactMap {
                    guard let data = try? Data(contentsOf: $0),
                          let summary = try? JSONDecoder().decode(WorkoutCompletion.self, from: data),
                          summary.savedAt >= cutoff else { return nil }
                    return summary
                }
                return (recordings, completions)
            }.value
            if !found.isEmpty {
                found.forEach { history.add($0) }
                save()
            }
            offerSummary(from: completions)
        }
    }

    private func offerSummary(from completions: [WorkoutCompletion]) {
        let dismissed = UserDefaults.standard.double(forKey: "dismissedWorkoutSummary")
        let latest = completions.filter { summary in
            summary.savedAt.timeIntervalSince1970 > dismissed
                && summary.setIDs.allSatisfy(history.knows)
                && summary.setIDs.contains { history.entries[$0] != nil }
        }.max { $0.savedAt < $1.savedAt }
        guard let latest, completionDate.map({ latest.savedAt > $0 }) ?? true else { return }
        workoutReady = latest.setIDs.first { history.entries[$0] != nil }
        completionDate = latest.savedAt
    }

    func dismissSummary() {
        if let completionDate {
            UserDefaults.standard.set(completionDate.timeIntervalSince1970, forKey: "dismissedWorkoutSummary")
        }
        workoutReady = nil
        completionDate = nil
    }

    /// Records a phone-only session without creating raw watch files or sending corrections.
    func saveManualWorkout(_ entries: [SetEntry]) -> Bool {
        var updated = history
        entries.forEach { updated.add($0) }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(updated).write(to: url, options: .atomic)
            history = updated
            refresh()
            return true
        } catch {
            return false
        }
    }

    func update(_ entry: SetEntry) {
        history.update(entry)
        save()
        let entry = history.entries[entry.id] ?? entry
        RecordingSync.shared.sendCorrection(entry, latest: history.isLatest(entry))
    }

    func remove(_ id: UUID) {
        history.remove(id)
        save()
        try? FileManager.default.removeItem(at: RecordingFiles.url(id))
    }

    /// Copies a set so a missed one takes a tap or two to add.
    func add(after last: SetEntry) -> SetEntry {
        var entry = last
        entry.id = UUID()
        entry.start = last.end.addingTimeInterval(1)
        entry.end = entry.start
        entry.note = ""
        entry.reportedRIR = nil
        entry.stopReason = nil
        entry.predictedRepsInReserve = nil
        entry.edited = true
        entry.checked = true
        history.add(entry)
        save()
        return entry
    }

    /// Exercise names, with the ones this person does first.
    var names: [String] {
        var counts = [String: Int]()
        for set in workouts.flatMap(\.sets) { counts[set.exercise, default: 0] += 1 }
        let used = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
        return used + Exercises.all.filter { counts[$0] == nil }.sorted()
    }
}
