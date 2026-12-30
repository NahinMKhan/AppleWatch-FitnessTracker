import CoreTransferable
import SwiftUI

struct PhoneRecording: Identifiable {
    let id: URL
    let date: Date
    let session: String
    let participant: String
    let exercise: String
    let details: String

    init(file: URL) {
        id = file
        let reader = try? FileHandle(forReadingFrom: file)
        defer { try? reader?.close() }
        let data = (try? reader?.read(upToCount: 4096)) ?? Data()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        var fields = [String: String]()
        if lines.count > 1 {
            let values = lines[1].split(separator: ",", omittingEmptySubsequences: false)
            for (key, value) in zip(lines[0].split(separator: ","), values) {
                fields[String(key)] = String(value)
            }
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        date = fields["start_utc"].flatMap(formatter.date(from:))
            ?? (try? file.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
        session = fields["session_id"] ?? "Legacy"
        participant = fields["participant_id"] ?? ""
        exercise = fields["label"] ?? "Recording"
        var parts: [String] = []
        if let number = fields["set_number"], !number.isEmpty {
            parts.append("Set \(number)")
            if let weight = fields["weight"], let unit = fields["unit"], !weight.isEmpty {
                parts.append(Double(weight) == 0 ? "Bodyweight" : "\(Double(weight)?.formatted() ?? weight) \(unit)")
            }
            if let reps = fields["completed_reps"], !reps.isEmpty { parts.append("\(reps) reps") }
            if let rir = fields["reported_rir"], !rir.isEmpty { parts.append("RIR \(rir)") }
        }
        if fields["end_trigger"].map({ !["manual", "auto"].contains($0) }) == true { parts.append("Interrupted") }
        details = parts.joined(separator: " · ")
    }
}

/// A recording to share, with any corrections from the history written into it.
private struct RecordingExport: Transferable {
    let file: URL
    let entry: SetEntry?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { item in
            guard let entry = item.entry, entry.edited else { return SentTransferredFile(item.file) }
            let csv = entry.corrected(csv: try String(contentsOf: item.file, encoding: .utf8))
            let folder = URL.temporaryDirectory.appendingPathComponent("export", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let copy = folder.appendingPathComponent(item.file.lastPathComponent)
            try csv.write(to: copy, atomically: true, encoding: .utf8)
            return SentTransferredFile(copy)
        }
    }
}

/// Everything one workout recorded, sets or not. Useful when the watch missed something.
private struct WholeWorkout: Identifiable {
    let id: URL
    let files: [URL]                // motion and diary
    let date: Date
    let bytes: Int64

    static func all() -> [WholeWorkout] {
        let extras = ((try? RecordingFiles.pending()) ?? []).filter { RecordingFiles.extras.contains($0.pathExtension) }
        return Dictionary(grouping: extras) { $0.deletingPathExtension() }.map { name, files in
            let facts = files.compactMap { try? $0.resourceValues(forKeys: [.creationDateKey, .fileSizeKey]) }
            return WholeWorkout(id: name, files: files, date: start(files) ?? facts.compactMap(\.creationDate).min() ?? .distantPast,
                                bytes: facts.reduce(0) { $0 + Int64($1.fileSize ?? 0) })
        }
        .sorted { $0.date > $1.date }
    }

    /// The diary's first line has the time the workout began. The file's own date is when it arrived.
    private static func start(_ files: [URL]) -> Date? {
        struct Line: Decodable { let time: Date }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let diary = files.first(where: { $0.pathExtension == "diary" }), let text = try? Data(contentsOf: diary),
              let first = text.split(separator: 10).first else { return nil }
        return try? decoder.decode(Line.self, from: first).time
    }
}

/// The raw motion files, for training and research.
struct RecordingsView: View {
    @ObservedObject var store: HistoryStore
    @State private var files: [PhoneRecording]?
    @State private var whole: [WholeWorkout] = []
    @State private var bytes: Int64 = 0
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let files {
                    if files.isEmpty && whole.isEmpty {
                        ContentUnavailableView("No recordings", systemImage: "waveform.path",
                                               description: Text("Motion files from your watch are kept here for export."))
                    } else { recordings(files) }
                } else { ProgressView() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .phoneBackdrop()
            .navigationTitle("Recordings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", role: .cancel) { dismiss() }.tint(Style.negative) }
                if let files, !files.isEmpty {
                    ToolbarItem(placement: .primaryAction) { share(files) { Text("Export all") } }
                }
            }
        }
        .preferredColorScheme(.dark)
        .task { await load() }
        .confirmationDialog("Delete all motion files?", isPresented: $deleting, titleVisibility: .visible) {
            Button("Delete files", role: .destructive) {
                (files?.map(\.id) ?? []).forEach { try? FileManager.default.removeItem(at: $0) }
                whole.flatMap(\.files).forEach { try? FileManager.default.removeItem(at: $0) }
                Task { await load() }
            }
        } message: { Text("Your workouts and progress stay. Files that were never exported can't be recovered.") }
    }

    private func load() async {
        let found = await Task.detached { () -> ([PhoneRecording], [WholeWorkout], Int64) in
            let urls = (try? RecordingFiles.all()) ?? [], whole = WholeWorkout.all()
            let size = urls.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            return (urls.map(PhoneRecording.init).sorted { $0.date > $1.date }, whole, size + whole.reduce(0) { $0 + $1.bytes })
        }.value
        (files, whole, bytes) = found
    }

    private func entry(_ file: PhoneRecording) -> SetEntry? {
        UUID(uuidString: file.id.deletingPathExtension().lastPathComponent).flatMap { store.history.entries[$0] }
    }

    /// Corrected sets show what the export will contain.
    private func details(_ file: PhoneRecording) -> String {
        guard let entry = entry(file), entry.edited else { return file.details }
        let weight = entry.weight.map { $0 == 0 ? "Bodyweight" : "\($0.formatted()) \(entry.unit)" }
        return [weight, entry.reps.map { "\($0) reps" }, "Corrected"].compactMap { $0 }.joined(separator: " · ")
    }

    private func share<L: View>(_ files: [PhoneRecording], @ViewBuilder label: () -> L) -> some View {
        let items = files.map { file in
            RecordingExport(file: file.id, entry: entry(file))
        }
        return ShareLink(items: items, preview: { SharePreview($0.file.lastPathComponent) }, label: label)
    }

    private func recordings(_ all: [PhoneRecording]) -> some View {
        let groups = Dictionary(grouping: all, by: \.session)
        let sessions = groups.values.sorted { $0[0].date > $1[0].date }
        return List {
            Section {
                LabeledContent("Space used", value: bytes.formatted(.byteCount(style: .file)))
                Button("Delete motion files", role: .destructive) { deleting = true }.tint(Style.negative)
            }
            .listRowBackground(Style.surface)
            if !whole.isEmpty {
                Section {
                    ForEach(whole) { workout in
                        ShareLink(items: workout.files) {
                            LabeledContent(workout.date.formatted(date: .abbreviated, time: .shortened),
                                           value: workout.bytes.formatted(.byteCount(style: .file)))
                        }
                    }
                } header: { Text("Whole workouts") } footer: {
                    Text("All motion of a workout, with a log of the sensors. Share one when the watch missed a set.")
                }
                .listRowBackground(Style.surface)
            }
            ForEach(sessions, id: \.first?.session) { files in section(files) }
        }
        .scrollContentBackground(.hidden)
    }

    private func section(_ files: [PhoneRecording]) -> some View {
            Section {
                ForEach(files) { file in
                    share([file]) {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(entry(file)?.exercise ?? file.exercise).font(.headline)
                                if !file.details.isEmpty { Text(details(file)).font(.subheadline) }
                                Text(file.date, style: .time).font(.caption).foregroundStyle(.secondary)
                            }
                            .foregroundStyle(.white)
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .listRowBackground(Style.surface)
                }
            } header: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(files[0].date, style: .date)
                        if files[0].session == "Legacy" {
                            Text("Earlier recordings")
                        } else {
                            Text("\(files[0].participant.prefix(6)) · \(files[0].session.prefix(6))")
                        }
                    }
                    Spacer()
                    share(files) { Text("Export") }
                }
            }
    }
}
