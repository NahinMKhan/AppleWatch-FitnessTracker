import SwiftUI

enum FeedScope: String, CaseIterable {
    case all = "All activity"
    case mine = "Mine"
    case friends = "Friends"
}

struct WorkoutsView: View {
    @ObservedObject var store: HistoryStore
    let displayName: String
    @Binding var scope: FeedScope
    @State private var showingRecordings = false
    @State private var summaryID: UUID?

    private var workouts: [WorkoutEntry] {
        switch scope {
        case .all: store.workouts
        case .mine: store.workouts.filter(store.isMine)
        case .friends: store.workouts.filter { !store.isMine($0) }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    LiveWorkoutPanel(names: store.names)
                    if let ready = store.workoutReady {
                        summaryNotice(ready)
                    }
                    let strangers = store.strangers
                    if !strangers.isEmpty { question(about: strangers) }
                    filters
                    if workouts.isEmpty {
                        emptyFeed
                    } else {
                        let feed = workouts
                        ForEach(feed) { workout in
                            NavigationLink(value: workout.id) {
                                WorkoutCard(workout: workout, author: author(for: workout),
                                            highlights: WorkoutHighlights(workout: workout, history: store.workouts, me: store.me))
                            }
                            .buttonStyle(.plain)
                            if workout.id != feed.last?.id {
                                Rectangle()
                                    .fill(Style.edge)
                                    .frame(height: 1)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 96)
            }
            .refreshable { store.importRecordings() }
            .safeAreaInset(edge: .top, spacing: 0) {
                PhoneHeader(title: "Home") {
                    Button {
                        showingRecordings = true
                    } label: {
                        Image(systemName: "waveform")
                            .font(.body.weight(.medium))
                            .frame(width: 44, height: 44)
                            .phoneGlass(interactive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Recordings")
                }
            }
            .phoneBackdrop()
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: UUID.self) { WorkoutDetail(store: store, id: $0) }
            .navigationDestination(item: $summaryID) { id in
                WorkoutDetail(store: store, id: id, asSummary: true)
            }
            .sheet(isPresented: $showingRecordings) { RecordingsView(store: store) }
        }
    }

    private func summaryNotice(_ id: UUID) -> some View {
        HStack(spacing: 12) {
            Button {
                summaryID = id
                store.dismissSummary()
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle").foregroundStyle(Style.accent)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Workout saved").font(.headline)
                        Text("View your summary").font(.subheadline).foregroundStyle(Style.muted)
                    }
                    Spacer(minLength: 4)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            Button("Dismiss summary", systemImage: "xmark") {
                store.dismissSummary()
            }
            .labelStyle(.iconOnly)
            .foregroundStyle(Style.negative)
            .frame(width: 44, height: 44)
        }
        .buttonStyle(.plain)
        .padding(12)
        .phonePanel(radius: 14)
        .padding(.bottom, 12)
    }

    /// Someone shares the watch, or it made up a new ID when its app was installed again.
    private func question(about workouts: [WorkoutEntry]) -> some View {
        let person = workouts[0].sets[0].person, day = workouts[0].start.formatted(.dateTime.month().day())
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(workouts.count == 1 ? "Is this workout yours?" : "Are these workouts yours?").font(.headline)
                Text(workouts.count == 1 ? "The one from \(day) has another lifter ID. Installing the watch app again also does that."
                     : "\(workouts.count.formatted(.number)) workouts, the last on \(day), have another lifter ID. Installing the watch app again also does that.")
                    .font(.subheadline).foregroundStyle(Style.muted)
            }
            HStack(spacing: 24) {
                Button("Yes, mine") { store.answer(person, isMe: true) }.foregroundStyle(Style.accent)
                Button("Someone else’s") { store.answer(person, isMe: false) }.foregroundStyle(Style.muted)
            }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.plain)
            .frame(minHeight: 44)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .phonePanel(radius: 14)
        .padding(.bottom, 12)
    }

    private var filters: some View {
        HStack(spacing: 24) {
            ForEach(FeedScope.allCases, id: \.self) { option in
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { scope = option }
                } label: {
                    VStack(spacing: 8) {
                        Text(option.rawValue)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(scope == option ? .white : Style.muted)
                        Rectangle()
                            .fill(scope == option ? Style.accent : .clear)
                            .frame(height: 2)
                    }
                    .frame(minHeight: 44, alignment: .bottom)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(scope == option ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .background(alignment: .bottom) { Rectangle().fill(Style.line).frame(height: 1) }
    }

    private var emptyFeed: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: scope == .friends ? "person.2" : "figure.strengthtraining.traditional")
                .font(.title2).foregroundStyle(Style.accent)
                .accessibilityHidden(true)
            Text(scope == .friends ? "No friends’ workouts yet" : "No workouts yet")
                .font(Style.cardTitle).tracking(-0.4)
            Text(scope == .friends
                 ? "Workouts from other lifters on your shared watch appear here."
                 : "Finish a workout on your Apple Watch or tap + to log one here.")
                .font(Style.body).foregroundStyle(Style.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 32)
    }

    private func author(for workout: WorkoutEntry) -> String {
        store.isMine(workout) ? Style.name(displayName) : Style.lifter(workout.sets[0].person)
    }
}

private struct LiveWorkoutPanel: View {
    private struct Edit: Identifiable {
        let workout: UUID
        let set: LiveWorkoutStatus.SetSummary
        var id: UUID { self.set.id }
    }

    let names: [String]
    @ObservedObject private var sync = RecordingSync.shared
    @State private var edit: Edit?
    @State private var session: LiveWorkoutStatus?

    var body: some View {
        // The sheets hang on the stack, so an edit stays open when the workout ends.
        VStack(spacing: 0) {
            if let status = sync.liveWorkout, status.phase != .ended {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let age = status.age(at: timeline.date)
                    if age < LiveWorkoutStatus.gone {
                        panel(status, now: timeline.date, stale: age > LiveWorkoutStatus.stale)
                    }
                }
            }
        }
        .sheet(item: $session) { LiveWorkoutDetail(initial: $0, names: names) }
        .sheet(item: $edit) { selected in
            LiveSetEditor(workout: selected.workout, set: selected.set, names: names)
        }
    }

    private func panel(_ status: LiveWorkoutStatus, now: Date, stale: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                session = status
            } label: {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Label(stale ? "Waiting for Apple Watch" : "Live on Apple Watch", systemImage: "applewatch")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(stale ? Style.muted : Style.accent)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold)).foregroundStyle(Style.muted)
                            .accessibilityHidden(true)
                    }
                    LiveSetHeading(status: status, now: now, stale: stale)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens all sets in this workout")

            if let last = status.lastSet {
                Rectangle().fill(Style.line).frame(height: 1)
                HStack(spacing: 12) {
                    Button {
                        session = status
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Last set").font(.caption).foregroundStyle(Style.muted)
                            Text("\(last.title) · \(last.repsText)")
                                .font(.subheadline)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    Button {
                        edit = Edit(workout: status.workout, set: last)
                    } label: {
                        Text("Edit").font(.subheadline.weight(.semibold)).foregroundStyle(Style.accent)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .disabled(stale)
                    .accessibilityLabel("Edit last set")
                }
                .buttonStyle(.plain)
            }
        }
        .padding(16)
        .phonePanel()
        .padding(.bottom, 8)
    }

}

private struct LiveSetHeading: View {
    let status: LiveWorkoutStatus
    let now: Date
    let stale: Bool

    private var title: String {
        switch status.phase {
        case .ready: "Ready to lift"
        case .lifting: status.exercise ?? "Identifying exercise…"
        case .resting: "Resting"
        case .interrupted: "Motion interrupted"
        case .ended: "Workout ended"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(Style.cardTitle).tracking(-0.4)
                Spacer(minLength: 4)
                if status.phase == .lifting, status.reps > 0 {
                    Text(status.repsText)
                        .font(.title3.weight(.semibold)).monospacedDigit()
                        .contentTransition(.numericText())
                }
            }
            if let since = status.since, status.phase == .lifting || status.phase == .resting {
                let seconds = max(0, Int((stale ? status.updated : now).timeIntervalSince(since)))
                Text(Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond)))
                    .font(.subheadline.monospacedDigit()).foregroundStyle(Style.muted)
            }
            if stale { Text("Waiting for an update from Apple Watch").font(.caption).foregroundStyle(Style.muted) }
        }
    }
}

private struct LiveWorkoutDetail: View {
    let initial: LiveWorkoutStatus
    let names: [String]
    @ObservedObject private var sync = RecordingSync.shared
    @Environment(\.dismiss) private var dismiss
    @State private var editing: LiveWorkoutStatus.SetSummary?
    @State private var seen: LiveWorkoutStatus?

    private var status: LiveWorkoutStatus {
        var last = seen ?? initial
        guard let latest = sync.liveWorkout else { return last }
        if latest.workout == initial.workout { return latest }
        last.phase = .ended         // the watch is on to the next workout
        return last
    }

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let stale = status.phase != .ended && status.age(at: timeline.date) > LiveWorkoutStatus.stale
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        LiveSetHeading(status: status, now: timeline.date, stale: stale)
                            .padding(16)
                            .phonePanel()
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Completed exercises").font(Style.cardTitle).tracking(-0.4)
                                .accessibilityAddTraits(.isHeader)
                            if status.sets.isEmpty {
                                Text("Your sets will appear here as you finish them.")
                                    .foregroundStyle(Style.muted)
                            }
                            ForEach(exerciseGroups, id: \.name) { group in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(group.name)
                                        .font(.headline)
                                        .accessibilityAddTraits(.isHeader)
                                    ForEach(Array(group.sets.enumerated()), id: \.element.id) { index, set in
                                        setRow(set, number: index + 1, disabled: stale || status.phase == .ended)
                                    }
                                }
                                .padding(.vertical, 8)
                            }
                        }
                    }
                    .padding(20)
                }
            }
            .phoneBackdrop()
            .navigationTitle("Current workout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", role: .cancel) { dismiss() }.tint(Style.negative) }
            }
            .sheet(item: $editing) { set in
                LiveSetEditor(workout: initial.workout, set: set, names: names)
            }
            .onChange(of: sync.liveWorkout) { _, latest in
                if let latest, latest.workout == initial.workout { seen = latest }
            }
        }
    }

    private var exerciseGroups: [(name: String, sets: [LiveWorkoutStatus.SetSummary])] {
        let sets = status.sets
        var seen = Set<String>()
        let grouped = Dictionary(grouping: sets, by: \.title)
        return sets.compactMap { set in
            guard seen.insert(set.title).inserted, let matching = grouped[set.title] else { return nil }
            return (set.title, matching)
        }
    }

    private func setRow(_ set: LiveWorkoutStatus.SetSummary, number: Int, disabled: Bool) -> some View {
        VStack(spacing: 0) {
            Button {
                editing = set
            } label: {
                HStack(spacing: 12) {
                    Text("Set \(number.formatted(.number))")
                        .font(.subheadline)
                        .foregroundStyle(Style.muted)
                    Spacer(minLength: 4)
                    Text(set.repsText)
                        .font(.subheadline.monospacedDigit())
                    Text(set.weightText)
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(Style.muted)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Style.muted)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(disabled)
            .accessibilityHint("Opens this set for editing")
            Rectangle().fill(Style.line).frame(height: 1).accessibilityHidden(true)
        }
    }

}

private struct LiveSetEditor: View {
    let workout: UUID
    let set: LiveWorkoutStatus.SetSummary
    let names: [String]
    @State private var exercise: String
    @State private var reps: Int
    @State private var weight: String
    @State private var saving = false
    @State private var failed = false
    @Environment(\.dismiss) private var dismiss

    init(workout: UUID, set: LiveWorkoutStatus.SetSummary, names: [String]) {
        self.workout = workout
        self.set = set
        self.names = names
        _exercise = State(initialValue: set.exercise)
        _reps = State(initialValue: set.reps)
        _weight = State(initialValue: Self.text(set.pounds))
    }

    private static func text(_ pounds: Double?) -> String { pounds.map { $0.formatted(.number.grouping(.never)) } ?? "" }
    private var guessed: Bool { exercise == set.exercise && set.needsCheck == true }

    private var typedWeight: String { weight.trimmingCharacters(in: .whitespaces) }

    private var parsedWeight: Double? {
        // Kilograms don't fit in three decimals, so an untouched field keeps the exact weight.
        typedWeight == Self.text(set.pounds) ? set.pounds : Double(typedWeight.replacingOccurrences(of: ",", with: "."))
    }

    private var validWeight: Bool {
        typedWeight.isEmpty || parsedWeight.map { (0...3500).contains($0) } == true
    }

    private func save() {
        let fix = LiveCorrection(workout: workout, old: set, exercise: exercise, reps: reps, pounds: parsedWeight)
        guard !fix.isEmpty else { dismiss(); return }
        saving = true
        RecordingSync.shared.correctLiveSet(fix) { saved in
            saving = false
            if saved { dismiss() } else { failed = true }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        ExercisePicker(names: names, selection: $exercise)
                    } label: {
                        LabeledContent("Exercise", value: guessed ? set.title : exercise)
                    }
                    Stepper(value: $reps, in: 0...500) {
                        LabeledContent(set.eachSide == true ? "Reps each side" : "Reps", value: reps.formatted(.number))
                    }
                    HStack {
                        Text("Weight")
                        TextField(exercise == set.exercise ? "Not set" : "From your watch", text: $weight)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                        Text("lb").foregroundStyle(Style.muted)
                    }
                } footer: {
                    Text((guessed && exercise != "Exercise" ? "The watch guessed this exercise. Saving confirms it. " : "") + "To add a custom exercise, tap Exercise and type its name. The watch uses this set’s motion to learn the name. Use 0 for bodyweight. Leave weight blank to keep the watch’s value.")
                }
                .listRowBackground(Style.surface)
            }
            .onChange(of: exercise) {
                // An untouched weight belongs to the old name.
                let old = Self.text(set.pounds)
                if exercise != set.exercise { if weight == old { weight = "" } } else if weight.isEmpty { weight = old }
            }
            .scrollContentBackground(.hidden)
            .phoneBackdrop()
            .navigationTitle("Edit set")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() }.tint(Style.negative) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                    .disabled(saving || !Exercises.valid(exercise) || !validWeight)
                }
            }
            .alert("Set couldn’t be updated", isPresented: $failed) {
                Button("OK") {}
            } message: {
                Text("Make sure the watch is connected, the workout is still running and both apps are up to date, or edit the set in Home after it syncs.")
            }
        }
    }
}

private struct WorkoutCard: View {
    let workout: WorkoutEntry
    let author: String
    let highlights: WorkoutHighlights

    private var title: String {
        workout.exercises.count == 1 ? workout.exercises[0].name : "Strength workout"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                PhoneAvatar(name: author)
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(author) · \(workout.start.formatted(date: .omitted, time: .shortened))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Text(workout.start, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                        .font(.title3.weight(.semibold))
                        .tracking(-0.4)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Style.muted)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 12) {
                Text(title)
                    .font(.headline)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { metrics }
                    VStack(alignment: .leading, spacing: 12) { metrics }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                if workout.exercises.count > 1 {
                    ForEach(workout.exercises.prefix(3), id: \.name) { exercise in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(exercise.name).font(.subheadline)
                            Spacer(minLength: 8)
                            Text(exercise.sets.count == 1 ? "1 set" : "\(exercise.sets.count.formatted(.number)) sets")
                                .font(.subheadline.monospacedDigit()).foregroundStyle(Style.muted)
                        }
                    }
                }
                if workout.exercises.count > 3 {
                    Text("+\((workout.exercises.count - 3).formatted(.number)) more")
                        .font(Style.caption).foregroundStyle(Style.muted)
                }
                if !highlights.records.isEmpty {
                    let labels = WorkoutHighlights.RecordKind.allCases.filter { kind in
                        highlights.records.contains { $0.kind == kind }
                    }
                    Text(labels.map(\.rawValue).joined(separator: " • "))
                        .font(Style.caption.weight(.medium)).foregroundStyle(Style.accent)
                }
                if workout.unchecked > 0 {
                    Text(workout.unchecked == 1 ? "1 exercise name to confirm" : "\(workout.unchecked.formatted(.number)) exercise names to confirm")
                        .font(Style.caption).foregroundStyle(Style.muted)
                }
            }
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var metrics: some View {
        metric("Duration", "\(workout.minutes.formatted(.number)) min")
        metric("Volume", "\(workout.volume.formatted(.number.precision(.fractionLength(0...1)))) lbs")
        metric("Sets", workout.sets.count.formatted(.number))
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit()
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct PhoneAvatar: View {
    let name: String
    var size: CGFloat = 44

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size >= 56 ? .title2 : .subheadline, design: .rounded, weight: .semibold))
            .frame(width: size, height: size)
            .background(Style.panel, in: Circle())
            .overlay { Circle().strokeBorder(Style.edge, lineWidth: 1) }
            .accessibilityHidden(true)
    }
}

extension WorkoutEntry {
    var summary: String {
        var parts = [sets.count == 1 ? "1 set" : "\(sets.count.formatted(.number)) sets", "\(minutes.formatted(.number)) min"]
        if volume > 0 { parts.append("\(Int(volume).formatted()) lb lifted") }
        return parts.joined(separator: " · ")
    }
}

struct WorkoutDetail: View {
    @ObservedObject var store: HistoryStore
    let id: UUID
    var asSummary = false
    /// Editing can change which set comes first, so remember the whole session.
    @State private var session: String?
    @State private var person: String?
    @State private var editing: SetEntry?
    @Environment(\.dismiss) private var dismiss

    private var workout: WorkoutEntry? {
        store.workouts.first { $0.sets.contains { $0.id == id } }
            ?? store.workouts.first { $0.sets[0].session == session && $0.sets[0].person == person }
    }

    var body: some View {
        Group {
            if let workout {
                let highlights = WorkoutHighlights(workout: workout, history: store.workouts, me: store.me)
                List {
                    Section {
                        summaryPanel(workout, highlights: highlights)
                        if workout.unchecked > 0 {
                            Label("Swipe a set marked ? right if the name is correct, or tap it to change.", systemImage: "questionmark.circle.fill")
                                .font(.subheadline).foregroundStyle(Style.muted)
                        }
                    }
                    .listRowBackground(Style.surface)
                    ForEach(workout.exercises, id: \.name) { name, sets in
                        Section {
                            ForEach(Array(sets.enumerated()), id: \.element.id) { i, set in
                                let weightPR = highlights.records.contains { $0.setID == set.id }
                                Button { editing = set } label: { row(i + 1, set, weightPR: weightPR) }
                                    .buttonStyle(.plain)
                                    .swipeActions(edge: .leading) {
                                        if !set.checked {
                                            Button("Name is right", systemImage: "checkmark") { store.update(set) }.tint(Style.accent.opacity(0.75))
                                        }
                                    }
                            }
                            .onDelete { offsets in offsets.map { sets[$0].id }.forEach(store.remove) }
                        } header: {
                            HStack {
                                Text(name)
                                Spacer()
                                if highlights.records.contains(where: { $0.exercise == name && $0.kind == .volume }) {
                                    Text(WorkoutHighlights.RecordKind.volume.rawValue)
                                        .font(Style.caption.weight(.medium)).foregroundStyle(Style.accent)
                                        .textCase(nil)
                                }
                            }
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
                .contentMargins(.bottom, 96, for: .scrollContent)       // room for the dock
                .navigationTitle(asSummary ? "Workout summary" : workout.start.formatted(.dateTime.weekday(.wide).month().day()))
                .onAppear {
                    session = workout.sets[0].session
                    person = workout.sets[0].person
                }
            } else {
                Color.clear.onAppear { dismiss() }
            }
        }
        .phoneBackdrop()
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { SetEditor(store: store, set: $0) }
    }

    private func summaryPanel(_ workout: WorkoutEntry, highlights: WorkoutHighlights) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(workout.start.formatted(.dateTime.weekday(.wide).month().day()))
                    .font(Style.cardTitle).tracking(-0.4)
                Text("Started at \(workout.start.formatted(date: .omitted, time: .shortened))")
                    .font(.subheadline).foregroundStyle(Style.muted)
            }
            HStack(spacing: 12) {
                PhoneMetric(label: "Duration", value: "\(workout.minutes.formatted(.number)) min")
                PhoneMetric(label: "Volume", value: "\(workout.volume.formatted(.number.precision(.fractionLength(0...1)))) lb")
                PhoneMetric(label: "Sets", value: workout.sets.count.formatted(.number))
            }
            if !highlights.records.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(highlights.records) { record in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(record.kind.rawValue)
                                .font(Style.caption.weight(.semibold)).foregroundStyle(Style.accent)
                            Text("\(record.exercise) · \(record.valueText)").font(.subheadline)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func row(_ number: Int, _ set: SetEntry, weightPR: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(number.formatted(.number)).foregroundStyle(.secondary).frame(minWidth: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(set.repsText)
                if let estimate = set.reserveEstimate {
                    Text(estimate).font(.caption).foregroundStyle(Style.muted)
                }
                if !set.note.isEmpty { Text(set.note).font(.caption).foregroundStyle(.secondary) }
                if weightPR {
                    Text(WorkoutHighlights.RecordKind.weight.rawValue)
                        .font(Style.caption.weight(.medium)).foregroundStyle(Style.accent)
                }
            }
            Spacer()
            Text(set.weightText).foregroundStyle(set.weight == nil ? .secondary : .primary)
            if !set.checked { Image(systemName: "questionmark.circle.fill").foregroundStyle(Style.muted) }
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
                        LabeledContent("Reps", value: (set.reps ?? 0).formatted(.number))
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
                    .tint(Style.negative)
                }
                .listRowBackground(Style.surface)
            }
            .scrollContentBackground(.hidden)
            .phoneBackdrop()
            .navigationTitle("Edit set")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() }.tint(Style.negative) }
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
        .phoneBackdrop()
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
                if name == selection { Image(systemName: "checkmark").foregroundStyle(Style.accent) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(Style.surface)
    }
}

struct StartWorkoutView: View {
    @ObservedObject var store: HistoryStore
    let onSave: () -> Void
    @State private var savedWorkout: UUID?
    @State private var started = false          // something was typed in and not saved yet
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            if let savedWorkout {
                WorkoutDetail(store: store, id: savedWorkout, asSummary: true)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close", role: .cancel) { dismiss() }.tint(Style.negative)
                        }
                    }
            } else {
                startOptions
            }
        }
        .id(savedWorkout)
    }

    private var startOptions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "applewatch")
                        .font(.title2)
                        .accessibilityHidden(true)
                    Text("Apple Watch")
                        .font(Style.cardTitle).tracking(-0.4)
                    Text("Open FitnessTracker on your watch and tap Start workout. Sets sync to Home after you save the workout.")
                        .font(Style.body).foregroundStyle(Style.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .phonePanel()

                NavigationLink {
                    WhenOpened {
                        ManualWorkoutView(store: store) { id in
                            onSave()
                            savedWorkout = id
                        }
                    }
                } label: {
                    Label(started ? "Continue on iPhone" : "Log on iPhone", systemImage: "plus")
                        .font(.body.weight(.semibold))
                        .padding(16)
                        .frame(maxWidth: .infinity)
                        .foregroundStyle(Color(white: 0.08))
                        .background(Style.accent, in: RoundedRectangle(cornerRadius: 14))
                }
                .buttonStyle(.plain)
            }
            .padding(20)
        }
        .phoneBackdrop()
        .onAppear { started = store.draft != nil }
        .navigationTitle("Start workout")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close", role: .cancel) { dismiss() }.tint(Style.negative) }
        }
    }
}

/// A link builds its screen ahead of time, so opening it again could show what was typed before last time.
private struct WhenOpened<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View { content() }
}

private struct ManualWorkoutView: View {
    @ObservedObject var store: HistoryStore
    let finish: (UUID) -> Void
    @State private var workout: TypedWorkout
    @State private var saveFailed = false
    @State private var clearing = false

    init(store: HistoryStore, finish: @escaping (UUID) -> Void) {
        self.store = store
        self.finish = finish
        _workout = State(initialValue: store.draft ?? TypedWorkout())
    }

    var body: some View {
        Form {
            ForEach($workout.sets) { $set in
                Section {
                    NavigationLink {
                        ExercisePicker(names: store.names, selection: $set.exercise)
                    } label: {
                        LabeledContent("Exercise", value: set.exercise.isEmpty ? "Choose" : set.exercise)
                    }
                    Stepper(value: $set.reps, in: 1...500) {
                        LabeledContent("Reps", value: set.reps.formatted(.number))
                    }
                    HStack {
                        Text("Weight")
                        TextField("Optional", text: $set.weight)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                        Text("lbs").foregroundStyle(Style.muted)
                    }
                    Picker("Effort", selection: $set.effort) {
                        ForEach(TypedSet.Effort.allCases, id: \.self) { effort in
                            Text(effort.rawValue).tag(effort)
                        }
                    }
                    if workout.sets.count > 1 {
                        Button("Remove set", role: .destructive) { workout.sets.removeAll { $0.id == set.id } }
                            .tint(Style.negative)
                    }
                }
                .listRowBackground(Style.surface)
            }
            Section {
                Button("Add set", systemImage: "plus") {
                    var next = TypedSet()
                    if let last = workout.sets.last {
                        next.exercise = last.exercise
                        next.reps = last.reps
                        next.weight = last.weight
                    }
                    workout.sets.append(next)
                }
            } footer: {
                Text("Leave weight blank if unknown. Enter 0 for bodyweight.")
            }
            .listRowBackground(Style.surface)
            Section {
                DatePicker("Started", selection: Binding { workout.start } set: { workout.chosenStart = $0 }, in: ...Date())
                Stepper {
                    LabeledContent("Duration", value: "\(workout.minutes.formatted(.number)) min")
                } onIncrement: {
                    workout.chosenMinutes = min(600, (workout.minutes / 5 + 1) * 5)
                } onDecrement: {
                    workout.chosenMinutes = max(1, (workout.minutes - 1) / 5 * 5)
                }
            }
            .listRowBackground(Style.surface)
            if !workout.isEmpty {
                Section {
                    Button("Clear all", role: .destructive) { clearing = true }.tint(Style.negative)
                        .confirmationDialog("Clear this workout?", isPresented: $clearing, titleVisibility: .visible) {
                            Button("Clear all", role: .destructive) { workout = TypedWorkout() }
                        }
                } footer: { Text("Your entries stay here until you save or clear them.") }
                .listRowBackground(Style.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .phoneBackdrop()
        .navigationTitle("Log workout")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(!workout.sets.allSatisfy(\.valid))
            }
        }
        .onChange(of: workout.sets) { old, _ in workout.touch(before: old) }
        .onChange(of: workout) { store.draft = workout.isEmpty ? nil : workout }
        .alert("Workout couldn’t be saved", isPresented: $saveFailed) {
            Button("OK") {}
        } message: { Text("Your entries are still here. Try saving again.") }
    }

    private func save() {
        let entries = workout.entries()
        if let first = entries.first, store.saveManualWorkout(entries) {
            store.draft = nil
            finish(first.id)
        } else {
            saveFailed = true
        }
    }
}


#if DEBUG
#Preview("Workout detail with PRs") {
    let fixture = WorkoutPRPreview.make()
    NavigationStack {
        WorkoutDetail(store: fixture.store, id: fixture.workout.id, asSummary: true)
    }
    .preferredColorScheme(.dark)
    .tint(Style.accent)
}

#Preview("Workout card with PRs") {
    let fixture = WorkoutPRPreview.make()
    ScrollView {
        WorkoutCard(workout: fixture.workout, author: "You",
                    highlights: WorkoutHighlights(workout: fixture.workout, history: fixture.store.workouts))
            .padding(20)
    }
    .phoneBackdrop()
    .preferredColorScheme(.dark)
}

private enum WorkoutPRPreview {
    @MainActor
    static func make() -> (store: HistoryStore, workout: WorkoutEntry) {
        let date = Date()
        let lastWeek = date.addingTimeInterval(-604_800)
        let prior = [
            SetEntry(session: "preview-prior", exercise: "Bench Press", reps: 8, weight: 135,
                     start: lastWeek, end: lastWeek.addingTimeInterval(36)),
            SetEntry(session: "preview-prior", exercise: "Bench Press", reps: 8, weight: 135,
                     start: lastWeek.addingTimeInterval(126), end: lastWeek.addingTimeInterval(162))
        ]
        let sets = [
            SetEntry(session: "preview-today", exercise: "Bench Press", reps: 8, weight: 155,
                     start: date, end: date.addingTimeInterval(32), predictedRepsInReserve: 2),
            SetEntry(session: "preview-today", exercise: "Bench Press", reps: 9, weight: 145,
                     start: date.addingTimeInterval(122), end: date.addingTimeInterval(158), predictedRepsInReserve: 1),
            SetEntry(session: "preview-today", exercise: "Bench Press", reps: 9, weight: 135,
                     start: date.addingTimeInterval(248), end: date.addingTimeInterval(287),
                     note: "To failure", reportedRIR: "0", stopReason: "Failed next rep")
        ]
        var history = History()
        (prior + sets).forEach { history.add($0) }
        return (HistoryStore.preview(history: history), WorkoutEntry(sets: sets))
    }
}
#endif
