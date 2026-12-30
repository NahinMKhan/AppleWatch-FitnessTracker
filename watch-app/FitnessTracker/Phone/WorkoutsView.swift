import SwiftUI

struct WorkoutsView: View {
    @ObservedObject var store: HistoryStore
    @State private var showingRecordings = false

    var body: some View {
        NavigationStack {
            Group {
                if store.workouts.isEmpty {
                    ContentUnavailableView(
                        "No workouts yet", systemImage: "applewatch",
                        description: Text("Finish a workout on your Apple Watch. It shows up here by itself.")
                    )
                } else {
                    List(store.workouts) { workout in
                        NavigationLink(value: workout.id) { WorkoutCard(workout: workout) }
                            .listRowBackground(Style.surface)
                    }
                    .listRowSpacing(10)
                    .scrollContentBackground(.hidden)
                    .refreshable { store.importRecordings() }
                }
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Workouts")
            .navigationDestination(for: UUID.self) { WorkoutDetail(store: store, id: $0) }
            .toolbar {
                Menu {
                    if store.history.people.count > 1 {
                        Picker("Person", selection: $store.person) {
                            Text("Everyone").tag(String?.none)
                            ForEach(store.history.people, id: \.self) { Text($0.prefix(6)).tag(Optional($0)) }
                        }
                    }
                    Button("Recordings", systemImage: "waveform.path") { showingRecordings = true }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("More")
            }
            .sheet(isPresented: $showingRecordings) { RecordingsView(store: store) }
        }
    }
}

private struct WorkoutCard: View {
    let workout: WorkoutEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(workout.start, format: .dateTime.weekday(.wide).month().day()).font(.headline)
                Spacer()
                if workout.unchecked > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "questionmark.circle.fill")
                        Text("\(workout.unchecked)")
                    }
                    .font(.subheadline.weight(.semibold)).foregroundStyle(.orange)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(workout.unchecked == 1 ? "1 name to check" : "\(workout.unchecked) names to check")
                }
            }
            Text("\(workout.start, format: .dateTime.hour().minute()) · \(workout.summary)").font(.subheadline).foregroundStyle(.secondary)
            Text(workout.exercises.map(\.name).joined(separator: ", "))
                .font(.subheadline).lineLimit(2)
        }
        .padding(.vertical, 4)
    }
}

extension WorkoutEntry {
    var summary: String {
        var parts = [sets.count == 1 ? "1 set" : "\(sets.count) sets", "\(minutes) min"]
        if volume > 0 { parts.append("\(Int(volume).formatted()) lb lifted") }
        return parts.joined(separator: " · ")
    }
}

struct WorkoutDetail: View {
    @ObservedObject var store: HistoryStore
    let id: UUID
    /// Editing can change which set comes first, so remember the whole session.
    @State private var session: String?
    @State private var editing: SetEntry?
    @Environment(\.dismiss) private var dismiss

    private var workout: WorkoutEntry? {
        store.workouts.first { $0.sets.contains { $0.id == id } }
            ?? store.workouts.first { $0.sets[0].session == session }
    }

    var body: some View {
        Group {
            if let workout {
                List {
                    Section {
                        Text(workout.summary).foregroundStyle(.secondary)
                        if workout.unchecked > 0 {
                            Label("Swipe a set marked ? right if the name is correct, or tap it to change.", systemImage: "questionmark.circle.fill")
                                .font(.subheadline).foregroundStyle(.orange)
                        }
                    }
                    .listRowBackground(Style.surface)
                    ForEach(workout.exercises, id: \.name) { name, sets in
                        Section(name) {
                            let best = History.best(of: name, before: workout.start, in: store.workouts)
                            let top = sets.compactMap(\.pounds).max() ?? 0
                            let record = best.map { top > $0 && top > 0 } == true
                                ? sets.first { $0.pounds == top }?.id : nil
                            ForEach(Array(sets.enumerated()), id: \.element.id) { i, set in
                                Button { editing = set } label: { row(i + 1, set, record: set.id == record) }
                                    .buttonStyle(.plain)
                                    .swipeActions(edge: .leading) {
                                        if !set.checked {
                                            Button("Name is right", systemImage: "checkmark") { store.update(set) }.tint(.green)
                                        }
                                    }
                            }
                            .onDelete { offsets in offsets.map { sets[$0].id }.forEach(store.remove) }
                        }
                        .listRowBackground(Style.surface)
                    }
                    Section {
                        Button("Add a set", systemImage: "plus") {
                            if let last = workout.sets.last { editing = store.add(after: last) }
                        }
                    }
                    .listRowBackground(Style.surface)
                }
                .scrollContentBackground(.hidden)
                .navigationTitle(workout.start.formatted(.dateTime.weekday(.wide).month().day()))
                .onAppear { session = workout.sets[0].session }
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { SetEditor(store: store, set: $0) }
    }

    private func row(_ number: Int, _ set: SetEntry, record: Bool) -> some View {
        HStack(spacing: 12) {
            Text("\(number)").foregroundStyle(.secondary).frame(minWidth: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(set.repsText)
                if !set.note.isEmpty { Text(set.note).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if record {
                HStack(spacing: 4) {
                    Image(systemName: "trophy.fill")
                    Text("Best yet").fixedSize()
                }
                .font(.caption.weight(.semibold)).foregroundStyle(.green)
            }
            Text(set.weightText).foregroundStyle(set.weight == nil ? .secondary : .primary)
            if !set.checked { Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange) }
        }
        .monospacedDigit()
        .contentShape(Rectangle())
    }
}

private struct SetEditor: View {
    @ObservedObject var store: HistoryStore
    @State var set: SetEntry
    @State private var weight: String
    @Environment(\.dismiss) private var dismiss

    init(store: HistoryStore, set: SetEntry) {
        self.store = store
        _set = State(initialValue: set)
        _weight = State(initialValue: set.weight.map { $0 == 0 ? "" : $0.formatted(.number.grouping(.never)) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        ExercisePicker(names: store.names, selection: $set.exercise)
                    } label: {
                        LabeledContent("Exercise", value: set.checked ? set.exercise : set.exercise + "?")
                    }
                    Stepper(value: Binding { set.reps ?? 0 } set: { set.reps = $0 }, in: 0...500) {
                        LabeledContent("Reps", value: "\(set.reps ?? 0)")
                    }
                    Toggle("Each side", isOn: Binding { set.eachSide == true } set: { set.eachSide = $0 })
                    HStack {
                        Text("Weight")
                        TextField("Bodyweight", text: $weight)
                            .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        if !weight.isEmpty { Text(set.unit).foregroundStyle(.secondary) }
                    }
                } footer: {
                    Text("Each side is for one arm at a time, and counts the reps twice. Your watch learns from the names you fix.")
                }
                .listRowBackground(Style.surface)
                Section {
                    Button("Delete set", role: .destructive) {
                        store.remove(set.id)
                        dismiss()
                    }
                }
                .listRowBackground(Style.surface)
            }
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("Edit set")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let typed = weight.trimmingCharacters(in: .whitespaces)
                        if typed.isEmpty {
                            // Leave an unknown weight unknown. Clearing a number means bodyweight.
                            if set.weight != nil { set.weight = 0 }
                        } else {
                            set.weight = Double(typed.replacingOccurrences(of: ",", with: "."))
                        }
                        store.update(set)
                        dismiss()
                    }
                    .disabled(!valid)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private var valid: Bool {
        let typed = weight.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        return typed.isEmpty || Double(typed).map { (0...3500).contains($0) } == true
    }
}

private struct ExercisePicker: View {
    let names: [String]
    @Binding var selection: String
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    private var typed: String { search.trimmingCharacters(in: .whitespaces) }
    private var matches: [String] {
        typed.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(typed) }
    }

    var body: some View {
        List {
            ForEach(matches, id: \.self) { name in choice(name, title: name) }
            if Exercises.valid(typed), !names.contains(where: { $0.localizedCaseInsensitiveCompare(typed) == .orderedSame }) {
                choice(typed, title: "Use “\(typed)”")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Color.black.ignoresSafeArea())
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search or type a new name")
        .navigationTitle("Exercise")
    }

    private func choice(_ name: String, title: String) -> some View {
        Button {
            selection = name
            dismiss()
        } label: {
            HStack {
                Text(title)
                Spacer()
                if name == selection { Image(systemName: "checkmark").foregroundStyle(.green) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Style.surface)
    }
}

enum Style {
    static let surface = Color(white: 0.13)
}
