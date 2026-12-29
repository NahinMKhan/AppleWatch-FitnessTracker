import SwiftUI
import UIKit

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
                parts.append(Double(weight) == 0 ? "Bodyweight" : "\(weight) \(unit)")
            }
            if let reps = fields["completed_reps"], !reps.isEmpty { parts.append("\(reps) reps") }
            if let rir = fields["reported_rir"], !rir.isEmpty { parts.append("RIR \(rir)") }
        }
        if fields["end_trigger"].map({ !["manual", "auto"].contains($0) }) == true { parts.append("Interrupted") }
        details = parts.joined(separator: " · ")
    }
}

@main
struct FitnessPhoneApp: App {
    @Environment(\.scenePhase) private var phase
    // Opt in for a single development launch. Never persist this preference.
    @State private var keepAwake = ProcessInfo.processInfo.environment["FITNESS_TEST_AWAKE"] == "1"
    @StateObject private var sync = RecordingSync.shared

    init() { RecordingSync.shared.activate() }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                Group {
                    if sync.files.isEmpty {
                        ContentUnavailableView(
                            "No recordings yet", systemImage: "applewatch",
                            description: Text("Save a set on your paired Apple Watch. Recordings arrive here automatically.")
                        )
                    } else {
                        recordings
                    }
                }
                .background(Color.black.ignoresSafeArea())
                .navigationTitle("Recordings")
                .toolbar {
                    if keepAwake {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Allow Sleep") {
                                keepAwake = false
                                UIApplication.shared.isIdleTimerDisabled = false
                            }
                        }
                    }
                    if !sync.files.isEmpty {
                        ToolbarItem(placement: .topBarTrailing) {
                            ShareLink(items: sync.files.map(\.id)) { Text("Export all") }
                        }
                    }
                }
                .alert("Sync issue", isPresented: Binding(get: { sync.error != nil }, set: { _ in sync.error = nil })) {
                    Button("OK") {}
                } message: { Text(sync.error ?? "") }
            }
            .onChange(of: phase, initial: true) { _, state in
                UIApplication.shared.isIdleTimerDisabled = keepAwake && state == .active
            }
            .tint(.white)
            .preferredColorScheme(.dark)
        }
    }

    private var recordings: some View {
        let groups = Dictionary(grouping: sync.files, by: \.session)
        let sessions = groups.values.sorted { $0[0].date > $1[0].date }
        return List(sessions, id: \.first?.session) { files in
            Section {
                ForEach(files) { file in
                    ShareLink(item: file.id) {
                        HStack {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(file.exercise).font(.headline)
                                if !file.details.isEmpty { Text(file.details).font(.subheadline) }
                                Text(file.date, style: .time).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .listRowBackground(Color(white: 0.13))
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
                    ShareLink(items: files.map(\.id)) { Text("Export") }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .refreshable { sync.reload() }
    }
}
