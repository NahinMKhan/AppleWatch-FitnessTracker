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
    /// The workout the watch just saved, until its summary was opened.
    @Published private var completion: WorkoutCompletion?
    /// Which of the watch's lifters are this person.
    @Published private(set) var lifters = Lifters()
    private(set) var me: Set<String> = []

    var workoutReady: UUID? { completion?.setIDs.first { history.entries[$0] != nil } }

    private let url: URL

    private init(url: URL = URL.applicationSupportDirectory.appendingPathComponent("history.json"),
                 initialHistory: History? = nil) {
        self.url = url
        let defaults = UserDefaults.standard
        if let answers = defaults.data(forKey: "lifters").flatMap({ try? JSONDecoder().decode(Lifters.self, from: $0) }) {
            lifters = answers
        } else if let one = defaults.string(forKey: "mobileParticipant") {
            lifters = Lifters(mine: [one])          // from when only one could be picked
        }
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

    private func refresh() {
        me = lifters.me(in: history)
        workouts = history.workouts()
    }

    func isMine(_ workout: WorkoutEntry) -> Bool { me.contains(workout.sets[0].person) }

    /// Workouts of a lifter nobody was asked about yet, newest first.
    var strangers: [WorkoutEntry] {
        guard let person = lifters.unknown(in: history) else { return [] }
        return workouts.filter { $0.sets[0].person == person }
    }

    func answer(_ person: String, isMe: Bool) {
        lifters.answer(person, isMe: isMe, in: history)
        saveLifters()
    }

    func choose(_ people: Set<String>) {
        lifters.choose(people, among: history.people)
        saveLifters()
    }

    private func saveLifters() {
        UserDefaults.standard.set(try? JSONEncoder().encode(lifters), forKey: "lifters")
        refresh()
    }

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
        guard let latest, completion.map({ latest.savedAt > $0.savedAt }) ?? true else { return }
        completion = latest
    }

    func dismissSummary() {
        if let completion {
            UserDefaults.standard.set(completion.savedAt.timeIntervalSince1970, forKey: "dismissedWorkoutSummary")
        }
        completion = nil
    }

    /// A workout being typed in, kept in case the sheet or the app is closed before it is saved.
    var draft: TypedWorkout? {
        get { UserDefaults.standard.data(forKey: "typedWorkout").flatMap { try? JSONDecoder().decode(TypedWorkout.self, from: $0) } }
        set { UserDefaults.standard.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "typedWorkout") }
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

    /// The watch learns a name only when it was chosen or confirmed, never from typing a weight.
    func update(_ entry: SetEntry, named: Bool, all: Bool = false) {
        let before = history
        let changed = history.edit(entry, named: named, all: all).compactMap { history.entries[$0] }
        save()
        for set in changed {
            let answered = set.id == entry.id ? named : before.entries[set.id]?.exercise != set.exercise
            let latest = history.isLatest(set) && set.checked
            if answered || latest { RecordingSync.shared.sendCorrection(set, latest: latest, named: answered) }
        }
    }

    func others(like entry: SetEntry) -> [SetEntry] { history.others(like: entry) }
    func knows(_ id: UUID) -> Bool { history.entries[id] != nil }

    func remove(_ id: UUID) {
        history.remove(id)
        save()
        try? FileManager.default.removeItem(at: RecordingFiles.url(id))
    }

    /// A copy, so a missed set takes a tap or two to add. Saving it in the editor stores it.
    func copy(after last: SetEntry) -> SetEntry {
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
