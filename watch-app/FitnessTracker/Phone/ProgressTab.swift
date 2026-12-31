import Charts
import SwiftUI

struct ProfileView: View {
    @ObservedObject var store: HistoryStore
    @Binding var displayName: String

    @State private var editing = false
    @State private var nameDraft = ""
    @State private var peopleDraft: Set<String> = []
    @State private var weeks = 4
    @State private var showingProgress = false
    @State private var showingRecordings = false
    @State private var showingSettings = false

    private var workouts: [WorkoutEntry] { store.workouts.filter(store.isMine) }

    private struct Week: Identifiable {
        let date: Date
        let seconds: Double
        var id: Date { date }
    }

    private var activity: [Week] {
        let calendar = Calendar.current
        let today = Date()
        let start = calendar.dateInterval(of: .weekOfYear, for: today)?.start ?? calendar.startOfDay(for: today)
        return (0..<weeks).reversed().compactMap { offset in
            guard let date = calendar.date(byAdding: .weekOfYear, value: -offset, to: start),
                  let end = calendar.date(byAdding: .weekOfYear, value: 1, to: date) else { return nil }
            let seconds = workouts.filter { $0.start >= date && $0.start < end }
                .reduce(0.0) { $0 + max(0, $1.end.timeIntervalSince($1.start)) }
            return Week(date: date, seconds: seconds)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                identity
                separator
                activitySection
                separator
                VStack(spacing: 0) {
                    profileAction("Exercise progress", icon: "chart.line.uptrend.xyaxis") { showingProgress = true }
                    separator
                    profileAction("Recording exports", icon: "waveform") { showingRecordings = true }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 96)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            PhoneHeader(title: "Profile") {
                Button { showingSettings = true } label: {
                    Image(systemName: "gearshape")
                        .font(.body.weight(.medium))
                        .frame(width: 44, height: 44)
                        .phoneGlass(interactive: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
            }
        }
        .phoneBackdrop()
        .sheet(isPresented: $showingProgress) { ProgressTab(workouts: workouts) }
        .sheet(isPresented: $showingRecordings) { RecordingsView(store: store) }
        .sheet(isPresented: $showingSettings) { settings }
        .sheet(isPresented: $editing) { editProfile }
    }

    private var separator: some View {
        Rectangle().fill(Style.line).frame(height: 1).accessibilityHidden(true)
    }

    private var identity: some View {
        let volume = workouts.reduce(0) { $0 + $1.volume }
        let workoutCount = workouts.count.formatted(.number)
        let volumeText = "\(volume.formatted(.number.precision(.fractionLength(0...1)))) lb"

        return HStack(alignment: .top, spacing: 12) {
            PhoneAvatar(name: Style.name(displayName), size: 64)
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    nameDraft = displayName
                    peopleDraft = store.me
                    editing = true
                } label: {
                    HStack(spacing: 8) {
                        Text(Style.name(displayName))
                            .font(.title2.weight(.semibold))
                            .tracking(-0.3)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "pencil")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Style.muted)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Edit profile")
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 16) {
                        profileStat("Workouts", workoutCount)
                        if volume > 0 { profileStat("Total volume", volumeText) }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        profileStat("Workouts", workoutCount)
                        if volume > 0 { profileStat("Total volume", volumeText) }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }

    private func profileStat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(value).font(.title3.weight(.semibold)).monospacedDigit().tracking(-0.3)
            Text(title).font(.subheadline).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var activitySection: some View {
        let data = activity
        let thisWeek = data.last?.seconds ?? 0
        let minutes = Int(thisWeek / 60)
        let hours = minutes / 60
        let duration = hours == 0 ? "\(minutes.formatted(.number)) min" :
            "\(hours.formatted(.number)) hr \((minutes % 60).formatted(.number)) min"

        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Text("Training time").font(Style.cardTitle).tracking(-0.4)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Menu {
                    Picker("Activity range", selection: $weeks) {
                        Text("4 weeks").tag(4)
                        Text("12 weeks").tag(12)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(weeks.formatted(.number)) weeks")
                        Image(systemName: "chevron.down").imageScale(.small)
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Style.muted)
                    .frame(minHeight: 44)
                }
                .accessibilityLabel("Activity range")
                .accessibilityValue("\(weeks.formatted(.number)) weeks")
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(duration).font(.title3.weight(.semibold)).monospacedDigit().tracking(-0.3)
                Text("this week").font(.subheadline).foregroundStyle(Style.muted)
            }
            .accessibilityElement(children: .combine)

            if data.contains(where: { $0.seconds > 0 }) {
                activityChart(data)
            } else {
                Text("Training time will appear here after your first timed workout.")
                    .font(.subheadline).foregroundStyle(Style.muted)
                    .frame(minHeight: 96, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func activityChart(_ data: [Week]) -> some View {
        let peak = (data.map(\.seconds).max() ?? 0) / 3600
        let upper = max(0.5, ceil(peak * 2) / 2)
        let strideBy = upper <= 0.5 ? 0.25 : upper > 2 ? ceil(upper / 4) : 0.5
        let scale = ceil(upper / strideBy) * strideBy
        let labeledSlots = data.indices.filter { data.count <= 4 || $0.isMultiple(of: 3) || $0 == data.count - 1 }

        // Both marks and labels use the same week slot. A date interval mark
        // centers itself inside a week, while a date tick sits at its boundary.
        return Chart {
            ForEach(Array(data.enumerated()), id: \.element.id) { index, week in
                activityBar(week, slot: Double(index), current: index == data.count - 1)
            }
        }
        .chartXScale(domain: -0.5...(Double(data.count) - 0.5))
        .chartYScale(domain: 0...scale)
        .chartXAxis(.hidden)
        .chartYAxis {
            AxisMarks(position: .leading, values: .stride(by: strideBy)) { tick in
                AxisGridLine().foregroundStyle(Style.line)
                if let hour = tick.as(Double.self) {
                    AxisValueLabel {
                        Text(scale < 1 ? "\(Int(hour * 60).formatted(.number)) min" : "\(hour.formatted(.number)) h")
                            .foregroundStyle(Style.muted)
                    }
                }
            }
        }
        .frame(height: 200)
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let plot = proxy.plotFrame {
                    let frame = geometry[plot]
                    ForEach(labeledSlots, id: \.self) { slot in
                        if let x = proxy.position(forX: Double(slot)) {
                            Text(data[slot].date, format: .dateTime.month(.abbreviated).day())
                                .font(.caption2)
                                .foregroundStyle(Style.muted)
                                .fixedSize()
                                .position(x: frame.minX + x, y: frame.maxY + 12)
                        }
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .padding(.bottom, 24)
        .accessibilityLabel("Weekly training duration in hours")
    }

    private func activityBar(_ week: Week, slot: Double, current: Bool) -> some ChartContent {
        let minutes = Int(week.seconds / 60)
        let x = PlottableValue<Double>.value("Week", slot)
        let y = PlottableValue<Double>.value("Training hours", week.seconds / 3600)
        let width: CGFloat = weeks == 4 ? 32 : 12
        let mark = BarMark(x: x, y: y, width: .fixed(width))
        let label = week.date.formatted(.dateTime.month().day())
        return mark.clipShape(.rect(topLeadingRadius: 4, topTrailingRadius: 4))
            .foregroundStyle(Style.accent.opacity(current ? 1 : 0.58))
            .accessibilityLabel(label)
            .accessibilityValue("\(minutes.formatted(.number)) minutes")
    }

    private func profileAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 24).foregroundStyle(Style.muted)
                Text(title).font(Style.body)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Style.muted)
            }
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var settings: some View {
        NavigationStack {
            PhoneWorkoutSettings()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close", role: .cancel) { showingSettings = false }.tint(.white)
                    }
                }
        }
    }

    /// Everyone the watch has recorded, the latest first.
    private var lifters: [(person: String, workouts: [WorkoutEntry])] {
        let watch = store.workouts.filter { $0.sets[0].person != Lifters.phone }
        return Dictionary(grouping: watch) { $0.sets[0].person }.map { ($0.key, $0.value) }
            .sorted { $0.workouts[0].start > $1.workouts[0].start }
    }

    private var editProfile: some View {
        NavigationStack {
            Form {
                TextField("Display name", text: $nameDraft)
                    .listRowBackground(Style.surface)
                if lifters.count > 1 {
                    Section {
                        ForEach(lifters, id: \.person) { person, workouts in
                            Toggle(isOn: Binding { peopleDraft.contains(person) } set: { on in
                                if on { peopleDraft.insert(person) } else { peopleDraft.remove(person) }
                            }) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(Style.lifter(person))
                                    Text("\(workouts.count == 1 ? "1 workout" : "\(workouts.count.formatted(.number)) workouts"), last on \(workouts[0].start.formatted(.dateTime.month().day()))")
                                        .font(.caption).foregroundStyle(Style.muted)
                                }
                            }
                        }
                    } header: { Text("Which of these are you?") } footer: {
                        Text("Installing the watch app again gives you a new ID, so you can have several. Everyone else is under Friends.")
                    }
                    .listRowBackground(Style.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .phoneBackdrop()
            .navigationTitle("Edit profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { editing = false }.tint(.white)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        displayName = String(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
                        if peopleDraft != store.me { store.choose(peopleDraft) }
                        editing = false
                    }
                }
            }
        }
    }
}

private struct PhoneWorkoutSettings: View {
    @AppStorage("phoneDefaultRest") private var rest = 90
    @AppStorage("phoneRestRevision") private var revision = 0.0
    @AppStorage("confirmedRestRevision") private var confirmed = 0.0

    var body: some View {
        Form {
            Section {
                Picker("Rest between sets", selection: Binding(get: { rest }, set: {
                    RecordingSync.shared.setRestPreference($0)
                })) {
                    Text("Off").tag(0)
                    ForEach([45, 60, 90, 120, 180, 240], id: \.self) { seconds in
                        Text(Duration.seconds(seconds).formatted(.units(allowed: [.minutes, .seconds], width: .abbreviated)))
                            .tag(seconds)
                    }
                }
                .listRowBackground(Style.surface)
            } header: {
                Text("Workout")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Your watch taps you when this time is over. A time set on the watch for one exercise comes first.")
                    if revision > confirmed { Text("Waiting for Apple Watch to confirm the change.") }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .phoneBackdrop()
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Every exercise with its latest result. Tap one for its chart.
struct ProgressTab: View {
    let workouts: [WorkoutEntry]
    @Environment(\.dismiss) private var dismiss

    private var names: [String] {
        var seen = Set<String>()
        return workouts.flatMap { $0.exercises.map(\.name) }.filter { seen.insert($0).inserted }
    }

    var body: some View {
        NavigationStack {
            Group {
                if workouts.isEmpty {
                    ContentUnavailableView("Nothing to compare yet", systemImage: "chart.xyaxis.line",
                                           description: Text("Your progress on each exercise appears after your first workout."))
                } else {
                    List(names, id: \.self) { name in
                        let points = History.progress(of: name, in: workouts)
                        NavigationLink(value: name) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(name).font(.headline)
                                    if let last = points.last(where: { $0.weight != nil }) ?? points.last {
                                        Text((last.weight ?? 0) > 0 ? "\(last.weight!.formatted()) lb" : last.reps == 1 ? "1 rep" : "\(last.reps.formatted(.number)) reps")
                                            .font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if let change = History.change(of: name, points) { self.change(change.amount, weighted: change.weighted) }
                            }
                        }
                        .listRowBackground(Style.surface)
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Style.canvas.ignoresSafeArea())
            .navigationTitle("Progress")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", role: .cancel) { dismiss() }.tint(.white) }
            }
            .navigationDestination(for: String.self) { name in
                ExerciseProgress(name: name, all: History.progress(of: name, in: workouts))
            }
        }
    }

    /// Change since the first workout, in weight or, without any, in repetitions.
    private func change(_ amount: Double, weighted: Bool) -> some View {
        let unit = weighted ? "lb" : abs(amount) == 1 ? "rep" : "reps"
        return Text(amount == 0 ? "Same" : "\(amount > 0 ? "+" : "−")\(abs(amount).formatted()) \(unit)")
            .font(.subheadline.weight(.semibold)).monospacedDigit()
            .foregroundStyle(amount > 0 ? Style.accent : .secondary)
    }
}

struct ExerciseProgress: View {
    private enum Measure: String, CaseIterable { case weight = "Top weight", reps = "Most reps", volume = "Volume" }

    let name: String
    let all: [ProgressPoint]
    @State private var chosen: Measure?
    @State private var selected: Date?

    private var weighted: Bool { all.contains { ($0.weight ?? 0) > 0 } }
    /// A workout without a weight is unknown, not zero.
    private var points: [ProgressPoint] { measure == .reps ? all : all.filter { $0.weight != nil } }
    private var measure: Measure { chosen ?? (weighted ? .weight : .reps) }

    private func value(_ p: ProgressPoint) -> Double {
        switch measure {
        case .weight: p.weight ?? 0
        case .reps: Double(p.reps)
        case .volume: p.volume
        }
    }

    private func text(_ p: ProgressPoint) -> String {
        "\(value(p).formatted(.number.precision(.fractionLength(0...1)))) \(measure != .reps ? "lb" : p.reps == 1 ? "rep" : "reps")"
    }

    private var focus: ProgressPoint? {
        guard let selected else { return points.last }
        return points.min { abs($0.date.timeIntervalSince(selected)) < abs($1.date.timeIntervalSince(selected)) }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    if weighted {
                        Picker("Measure", selection: Binding { measure } set: { chosen = $0 }) {
                            ForEach(Measure.allCases, id: \.self) { Text($0.rawValue) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if let focus {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(text(focus)).font(.system(.title, design: .rounded, weight: .bold))
                            Text(focus.date, format: .dateTime.weekday().month().day()).font(.subheadline).foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if points.count > 1 { chart } else {
                        Text("Do it again to see a trend.").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
            .listRowBackground(Style.surface)
            Section("Workouts") {
                ForEach(points.reversed()) { p in
                    HStack {
                        Text(p.date, format: .dateTime.weekday().month().day())
                        Spacer()
                        Text(text(p)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
            }
            .listRowBackground(Style.surface)
        }
        .scrollContentBackground(.hidden)
        .background(Style.canvas.ignoresSafeArea())
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var chart: some View {
        Chart {
            ForEach(points) { p in
                LineMark(x: .value("Date", p.date), y: .value(measure.rawValue, value(p)))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(Style.accent)
            }
            if selected != nil, let focus {
                RuleMark(x: .value("Date", focus.date)).lineStyle(StrokeStyle(lineWidth: 1)).foregroundStyle(.white.opacity(0.35))
            }
            if let focus {
                PointMark(x: .value("Date", focus.date), y: .value(measure.rawValue, value(focus)))
                    .symbolSize(90).foregroundStyle(Style.accent)
            }
        }
        .chartXSelection(value: $selected)
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { AxisValueLabel(format: .dateTime.month().day()) } }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) {
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5)).foregroundStyle(.white.opacity(0.15))
                AxisValueLabel()
            }
        }
        .frame(height: 200)
    }
}
