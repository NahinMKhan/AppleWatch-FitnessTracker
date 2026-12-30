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
    /// Only matters when several people share the watch.
    @Published var person: String? { didSet { refresh() } }

    private let url = URL.applicationSupportDirectory.appendingPathComponent("history.json")

    private init() {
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
            let found = await Task.detached { () -> [SetEntry] in
                let files = (try? RecordingFiles.all()) ?? []
                return files.compactMap { file in
                    guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !known.knows(id),
                          let reader = try? FileHandle(forReadingFrom: file) else { return nil }
                    defer { try? reader.close() }
                    let head = (try? reader.read(upToCount: 4096)) ?? Data()
                    return SetEntry(csv: String(decoding: head, as: UTF8.self))
                }
            }.value
            guard !found.isEmpty else { return }
            found.forEach { history.add($0) }
            save()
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
