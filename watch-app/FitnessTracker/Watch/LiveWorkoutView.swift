import SwiftUI
import WatchKit

/// The whole hands-free workout. The screen follows what the wrist is doing.
/// Controls are one swipe to the right and music one to the left, as in Apple's Workout app.
struct LiveWorkoutView: View {
    @ObservedObject var workout: LiveWorkout
    let exercises: [String]
    @State private var page = 1
    @State private var added: SetID?
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.scenePhase) private var scene

    var body: some View {
        switch workout.phase {
        case .idle:
            EmptyView()
        case .starting:
            VStack {
                ProgressView("Starting workout…")
                Button("Cancel") { workout.cancelStart() }
            }
        case .running:
            TabView(selection: $page) {
                ControlsView(workout: workout) {
                    added = SetID(id: workout.addByHand())
                    page = 1
                }
                .tag(0)
                // The stack gives each screen the corner beside the clock.
                NavigationStack {
                    if let since = workout.blindSince {
                        BlindView(since: since)
                    } else if workout.live.start != nil {
                        LiftingView(workout: workout)
                    } else if let set = workout.log.sets.last {
                        // An open dialog must not act on the next set.
                        RestView(workout: workout, set: set, exercises: exercises).id(set.id)
                    } else {
                        ready
                    }
                }
                .tag(1)
                NowPlayingView().tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: dimmed ? .never : .automatic))
            // Raising the wrist, or lifting, always shows the workout and not the page someone left open.
            .onChange(of: scene) { _, now in if now != .active { page = 1 } }
            .onChange(of: workout.live.start != nil) { _, lifting in if lifting { page = 1 } }
            .sheet(item: $added) { SetEditor(workout: workout, id: $0.id, exercises: exercises, isNew: true) }
        case .summary:
            SummaryView(workout: workout, exercises: exercises)
        }
    }

    private var ready: some View {
        VStack(spacing: 6) {
            Image(systemName: "figure.strengthtraining.traditional").font(.largeTitle).foregroundStyle(.green)
            Text("Start lifting").font(.system(.title3, design: .rounded, weight: .bold))
            if workout.live.otherWrist && !workout.live.sensing {
                WristHint(workout: workout)
            } else {
                // One line either way, so nothing jumps when the first set begins.
                Text(workout.live.sensing ? "Looks like a set…" : "Swipe right to end")
                    .font(.caption).foregroundStyle(workout.live.sensing ? .green : .secondary).lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
    }
}

/// Nobody should lift for ten minutes in front of a watch that sees nothing.
private struct BlindView: View {
    let since: Date

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill").font(.title2).foregroundStyle(.orange)
            Text("Not tracking").font(.system(.title3, design: .rounded, weight: .bold))
            Elapsed(since: since).font(.headline)
            // The app has tried for a minute by then.
            TimelineView(.periodic(from: since, by: 1)) { now in
                Text(now.date.timeIntervalSince(since) < 60 ? "Restarting the sensors…" : "If this lasts, restart the watch.")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 8)
    }
}

/// A resting arm that keeps pointing up means the watch changed arms.
private struct WristHint: View {
    @ObservedObject var workout: LiveWorkout

    var body: some View {
        if workout.live.otherWrist {
            Button { workout.switchWrist() } label: {
                Label("Other wrist?", systemImage: "arrow.left.arrow.right")
                    .foregroundStyle(.orange).recorderControl()
            }
            .buttonStyle(.plain)
            .accessibilityHint("Tells the app that the watch changed wrists")
        }
    }
}

private struct SetID: Identifiable { let id: UUID }

/// Time since a moment. The system's own timer text turns into "<1 minute" when the wrist is down,
/// but a workout may still draw every second.
private struct Elapsed: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { now in
            let time = Duration.seconds(max(0, now.date.timeIntervalSince(since).rounded()))
            Text(time.formatted(.time(pattern: time < .seconds(3600) ? .minuteSecond : .hourMinuteSecond)))
                .monospacedDigit().lineLimit(1)
        }
    }
}

private extension View {
    /// Puts a few words in the free corner beside the clock, where they cost no height.
    func corner(_ text: String?, icon: String? = nil, color: Color = .secondary) -> some View {
        toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if let text {
                    HStack(spacing: 4) {
                        if let icon { Image(systemName: icon) }
                        Text(text)
                    }
                    .font(.system(.footnote, design: .rounded, weight: .semibold)).foregroundStyle(color)
                    .lineLimit(1).fixedSize()
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct LiftingView: View {
    @ObservedObject var workout: LiveWorkout
    /// As big as the watch allows, because the arm is busy.
    private static let size = WKInterfaceDevice.current().screenBounds.height * 0.38

    var body: some View {
        VStack(spacing: 0) {
            Text(workout.live.exercise ?? "Identifying…")
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .foregroundStyle(workout.live.exercise == nil ? .secondary : .primary)
                .lineLimit(1).minimumScaleFactor(0.6).fixedSize(horizontal: false, vertical: true)
            Text("\(workout.live.reps)")
                .font(.system(size: Self.size * (target == nil ? 1 : 0.88), weight: .bold, design: .rounded))
                .foregroundStyle(.green).monospacedDigit()
                .contentTransition(.numericText())
                .accessibilityLabel("\(workout.live.reps) reps")
            HStack(spacing: 8) {
                if let start = workout.liveStart {
                    Elapsed(since: start).fixedSize()
                }
                if let load = earlier.last?.load { Text(load.display).foregroundStyle(.secondary) }
            }
            .font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            if let target { Text(target).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7) }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: workout.live.reps)
        .corner(workout.live.exercise == nil ? nil : "Set \(earlier.count + 1)")
    }

    private var earlier: [LoggedSet] { workout.log.sets.filter { $0.exercise == workout.live.exercise } }

    /// The same set last time, to know what to beat.
    private var target: String? {
        workout.live.exercise.flatMap { workout.lastTime($0, set: earlier.count + 1) }
    }
}

private struct ControlsView: View {
    @ObservedObject var workout: LiveWorkout
    let add: () -> Void
    @State private var ending = false

    var body: some View {
        GeometryReader { page in
            ScrollView {
                VStack(spacing: 6) {
                    VStack(spacing: 6) {
                        if let start = workout.startedAt {
                            Elapsed(since: start).font(.system(.title, design: .rounded, weight: .semibold))
                        }
                        HStack(spacing: 10) {
                            Text(workout.log.sets.count == 1 ? "1 set" : "\(workout.log.sets.count) sets")
                            if let health = workout.health { Vitals(health: health) }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        if let health = workout.health { Paused(health: health) }
                        HStack(spacing: 8) {
                            control("End", icon: "xmark", tint: .red) { ending = true }
                            control("Add set", icon: "plus", tint: .green, action: add)
                        }
                        .padding(.top, 2)
                    }
                    .frame(minHeight: page.size.height + page.safeAreaInsets.bottom)
                    Button { workout.switchWrist() } label: {
                        Label(workout.rightWrist ? "Right wrist" : "Left wrist", systemImage: "arrow.left.arrow.right").recorderControl()
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Tap when the watch is worn on the other wrist")
                }
                .padding(.horizontal, 8)
            }
        }
        .confirmationDialog("End this workout?", isPresented: $ending) {
            Button("End workout") { workout.end() }
        }
    }

    private func control(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.title3.weight(.semibold)).foregroundStyle(tint)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(tint.opacity(0.22), in: RoundedRectangle(cornerRadius: 20))
                Text(title).font(.footnote).lineLimit(1).minimumScaleFactor(0.7)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// watchOS has its own pause button. Sets are still found, but calories are not counted.
private struct Paused: View {
    @ObservedObject var health: HealthSession

    var body: some View {
        if health.paused {
            Button { health.resume() } label: { Label("Paused · Resume", systemImage: "play.fill").recorderControl() }
                .buttonStyle(.plain)
        }
    }
}

private struct Vitals: View {
    @ObservedObject var health: HealthSession
    var pulse = true

    var body: some View {
        if pulse, let rate = health.heartRate {
            HStack(spacing: 3) {
                Image(systemName: "heart.fill")
                Text("\(Int(rate))").fixedSize()
            }
        }
        if let calories = health.calories, calories >= 1 { Text("\(Int(calories)) cal") }
    }
}

/// Shown between sets. Every control is optional.
private struct RestView: View {
    @ObservedObject var workout: LiveWorkout
    let set: LoggedSet
    let exercises: [String]
    @State private var timing = false
    @State private var removing = false
    private static let height = WKInterfaceDevice.current().screenBounds.height

    var body: some View {
        GeometryReader { page in
            ScrollView {
                VStack(spacing: 6) {
                    // What matters fills the screen. The rest starts below it.
                    VStack(spacing: 6) {
                        if let health = workout.health { Paused(health: health) }
                        WristHint(workout: workout)
                        time.padding(.top, -12)      // the corner above needs less room than the system keeps
                        SetFields(workout: workout, set: set, exercises: exercises, closesOnLift: true)
                    }
                    .frame(minHeight: set.needsCheck ? nil : page.size.height + page.safeAreaInsets.bottom)
                    if set.byHand {
                        Button { again() } label: { Label("Add another set", systemImage: "plus").recorderControl() }.buttonStyle(.plain)
                    }
                    SetExtras(workout: workout, set: set)
                    Button("Remove set") { removing = true }
                        .font(.caption).foregroundStyle(.secondary).buttonStyle(.plain).padding(.vertical, 8)
                }
                .padding(.horizontal, 6)
            }
        }
        .corner(status.text, icon: status.icon, color: status.color)
        .sheet(isPresented: $timing) {
            CrownChoice(title: "Rest", options: Self.times.map(Self.name), current: Self.name(workout.restTarget(for: set.exercise))) { pick in
                if let time = Self.times.first(where: { Self.name($0) == pick }) { workout.setRestTarget(time, for: set.exercise) }
                timing = false
            }
        }
        .confirmationDialog("Remove this set?", isPresented: $removing) {
            Button("Remove", role: .destructive) { workout.remove(set.id) }
        }
    }

    private func again() {
        Taps.rep()
        withAnimation(.snappy) { _ = workout.addByHand() }
    }

    private static let times = [0, 30, 45, 60, 75, 90, 120, 150, 180, 240, 300]
    private static func name(_ seconds: Int) -> String {
        seconds == 0 ? "No alert" : Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }

    private var status: (text: String, icon: String, color: Color) {
        if workout.live.sensing { ("New set…", "waveform", .green) }
        else if set.needsCheck { ("Which one?", "questionmark.circle.fill", .orange) }
        else { ("Set \(workout.log.number(of: set))", "checkmark.circle.fill", .green) }
    }

    @ViewBuilder private var time: some View {
        if workout.live.otherArm && workout.isEachSide(set) {
            Text("Other arm…").font(.system(.title2, design: .rounded, weight: .bold)).foregroundStyle(.green)
        } else if let rest = workout.restStart {
            Button { timing = true } label: {
                VStack(spacing: 0) {
                    Elapsed(since: rest)
                        .font(.system(size: Self.height * (set.needsCheck ? 0.12 : 0.2), weight: .bold, design: .rounded))
                        .minimumScaleFactor(0.5)
                        .foregroundStyle(workout.restOver ? .green : .white)
                    if !set.needsCheck, let last = workout.lastTime(set.exercise, set: workout.log.number(of: set) + 1, lead: "Next:") {
                        Text(last).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .allowsHitTesting(!set.needsCheck)      // the time belongs to the exercise, so its name comes first
            .accessibilityLabel(Text("Rest, \(rest, style: .timer)"))
            .accessibilityHint("Changes when the rest alert comes")
        }
    }
}

/// Repetitions, name and weight of one set. While the name is a guess, it comes first.
private struct SetFields: View {
    private enum Edit: String, Identifiable { case name, reps, weight; var id: String { rawValue } }

    @ObservedObject var workout: LiveWorkout
    let set: LoggedSet
    let exercises: [String]
    var closesOnLift = false        // the rest screen goes away when a set begins, and its sheets with it
    @State private var edit: Edit?
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        VStack(spacing: 6) {
            if set.needsCheck { question }
            HStack(spacing: 0) {
                step("minus", by: -1)
                Button { takeOther() } label: { count }
                    .accessibilityHint(set.otherCount.map { "Changes it to \($0)" } ?? "Opens a dial for bigger changes")
                step("plus", by: 1)
            }
            HStack(spacing: 5) {
                if !set.needsCheck {
                    Button { edit = .name } label: {
                        Text(set.exercise).font(set.exercise.count > 10 ? .footnote.weight(.medium) : .subheadline.weight(.medium))
                            .lineLimit(set.exercise.count > 10 ? 2 : 1).minimumScaleFactor(0.55).recorderControl(padding: 6)
                    }
                    .accessibilityHint("Changes the exercise")
                }
                Button { edit = .weight } label: {
                    Text(weight).accessibilityLabel(weight.replacingOccurrences(of: "\n", with: weight.hasPrefix("Add") ? " " : ""))
                        .font(.footnote.weight(.medium)).lineLimit(weight.contains("\n") ? 2 : 1)
                        .recorderControl(padding: 6, ink: set.load == nil && !set.needsCheck ? .green : .white)
                }
                .frame(width: set.needsCheck ? nil : 62)
            }
            .multilineTextAlignment(.center)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .buttonStyle(.plain)
        .sheet(item: $edit) { page in
            switch page {
            case .name:
                ExerciseChoice(likely: choices, all: exercises, current: set.exercise) {
                    answer($0)
                    edit = nil
                }
            case .reps:
                CrownChoice(title: "Reps", options: (0...200).map(String.init), current: String(set.reps)) {
                    if let reps = Int($0) { workout.setReps(reps, for: set.id) }
                    edit = nil
                }
            case .weight:
                WeightView(initial: set.load ?? Load(weight: Exercises.firstWeight(set.exercise)), startAfter: false) {
                    workout.setLoad($0, for: set.id)
                    edit = nil
                } interrupted: {
                    // The next set began before Done. Closing the dial still cancels.
                    if closesOnLift, workout.live.start != nil { workout.setLoad($0, for: set.id) }
                }
                .recorderPage()
            }
        }
    }

    /// The offered count is one tap. The dial is for everything else.
    private func takeOther() {
        guard let other = set.otherCount else { edit = .reps; return }
        Taps.rep()
        withAnimation(.snappy) { workout.setReps(other, for: set.id) }
    }

    private var count: some View {
        VStack(spacing: -4) {
            Text("\(set.reps)").font(.system(.title2, design: .rounded, weight: .bold)).monospacedDigit()
                .contentTransition(.numericText())
            if let other = set.otherCount {
                Text("or \(other)?").font(.caption2.weight(.semibold)).foregroundStyle(.orange)
            } else {
                Text(workout.isEachSide(set) ? "a side" : set.reps == 1 ? "rep" : "reps").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Every likely name is a button, best first, and one tap answers.
    private var question: some View {
        Group {
            Button { answer(set.exercise) } label: {
                VStack(spacing: -1) {
                    Text(set.exercise).minimumScaleFactor(0.55)
                    Label("Tap to confirm", systemImage: "checkmark").font(.caption2)
                }
                .recorderControl(selected: true, fill: .green)
            }
            .accessibilityLabel("Yes, \(set.exercise)")
            .doubleTap()
            ForEach(suggestions, id: \.self) { name in
                Button { answer(name) } label: { Text(name).recorderControl() }
            }
            Button { edit = .name } label: { Text("Something else…").recorderControl() }
        }
    }

    private var weight: String {
        guard let load = set.load else { return set.needsCheck ? "Add weight" : "Add\nweight" }
        return load.weight == 0 && !set.needsCheck ? "Body\nweight" : load.display
    }

    private var suggestions: [String] { workout.suggestions(for: set) }

    private func answer(_ name: String) {
        Taps.rep()
        withAnimation(.snappy) { workout.rename(set.id, to: name) }
    }

    /// Likely names first, then today's, then the ones done most often.
    private var choices: [String] {
        var seen = Set<String>()
        return ([set.exercise] + (set.byHand ? Exercises.byHand : []) + suggestions
                + workout.log.exercises.map(\.name) + workout.familiar).filter { seen.insert($0).inserted }
    }

    private func step(_ symbol: String, by amount: Int) -> some View {
        Button {
            Taps.rep()
            withAnimation(.snappy) { workout.setReps(set.reps + amount, for: set.id) }
        } label: {
            Image(systemName: symbol).font(.headline)
                .frame(width: 52, height: 44).background(RecorderStyle.surface, in: Capsule())
        }
        .opacity(dimmed ? 0 : 1)
        .accessibilityLabel(amount < 0 ? "One rep fewer" : "One rep more")
    }
}

/// What few people need after every set.
private struct SetExtras: View {
    @ObservedObject var workout: LiveWorkout
    let set: LoggedSet
    @State private var asking = false

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                if !set.needsCheck, Exercises.oneArm(set.exercise) || workout.isEachSide(set) {
                    Button { workout.toggleEachSide(set) } label: {
                        Text("Each side").recorderControl(selected: workout.isEachSide(set))
                    }
                    .accessibilityAddTraits(workout.isEachSide(set) ? .isSelected : [])
                    .accessibilityHint("One arm at a time, so the reps count twice")
                }
                Button { asking = true } label: { Text(set.repsLeft.map { "\($0) left" } ?? "Reps left?").recorderControl() }
                    .accessibilityHint("How many more you could have done")
            }
            if let slowdown = set.slowdown { Text("Last reps \(slowdown)% slower").font(.caption2).foregroundStyle(.secondary) }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .buttonStyle(.plain)
        .sheet(isPresented: $asking) {
            CrownChoice(title: "Reps left", options: ["Not set", "0", "1", "2", "3", "4", "5+"], current: set.repsLeft ?? "Not set") {
                workout.setRepsLeft($0 == "Not set" ? nil : $0, for: set.id)
                asking = false
            }
        }
    }
}

/// Every name is one tap, the likely ones first.
private struct ExerciseChoice: View {
    let likely: [String]
    let all: [String]
    let current: String
    let pick: (String) -> Void

    var body: some View {
        List {
            ForEach(likely, id: \.self, content: row)
            Section("All") { ForEach(all.filter { !likely.contains($0) }.sorted(), id: \.self, content: row) }
        }
    }

    private func row(_ name: String) -> some View {
        Button { pick(name) } label: {
            HStack {
                Text(name).lineLimit(2).minimumScaleFactor(0.7)
                Spacer(minLength: 4)
                if name == current { Image(systemName: "checkmark").foregroundStyle(.green) }
            }
        }
        .accessibilityAddTraits(name == current ? .isSelected : [])
    }
}

/// Opened from the summary, or right after adding a set by hand.
private struct SetEditor: View {
    @ObservedObject var workout: LiveWorkout
    let id: UUID
    let exercises: [String]
    var isNew = false
    @State private var removing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                if let set = workout.log[id] {
                    VStack(spacing: 6) {
                        SetFields(workout: workout, set: set, exercises: exercises)
                        SetExtras(workout: workout, set: set)
                        if !isNew {
                            Button("Remove set") { if set.byHand { remove() } else { removing = true } }
                                .font(.caption).foregroundStyle(.secondary).buttonStyle(.plain).padding(.vertical, 8)
                        }
                    }
                    .padding(.horizontal, 6)
                }
            }
            .toolbar {
                if isNew {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { remove() } }
                }
                // Changes to an existing set count at once, so the system's close button is enough there.
                if isNew {
                    ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } }
                }
            }
            .confirmationDialog("Remove this set?", isPresented: $removing) {
                Button("Remove", role: .destructive) { remove() }
            }
        }
        .recorderPage()
    }

    private func remove() {
        dismiss()
        workout.remove(id)
    }
}

private struct SummaryView: View {
    @ObservedObject var workout: LiveWorkout
    let exercises: [String]
    @State private var discarding = false
    @State private var editing: SetID?
    @State private var added: SetID?

    var body: some View {
        NavigationStack {
            if workout.saving {
                ProgressView("Saving…")         // sets leave the list one by one, which looks like losing them
            } else {
                list.toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", systemImage: "checkmark") { Task { await workout.save() } }
                    }
                }
            }
        }
        .sheet(item: $editing) { SetEditor(workout: workout, id: $0.id, exercises: exercises) }
        .sheet(item: $added) { SetEditor(workout: workout, id: $0.id, exercises: exercises, isNew: true) }
        .confirmationDialog("Discard this workout?", isPresented: $discarding) {
            Button("Discard", role: .destructive) { workout.discard() }
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                header
                ForEach(workout.log.exercises, id: \.name) { name, sets in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(name).font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        ForEach(sets) { set in
                            Button { editing = SetID(id: set.id) } label: { row(set) }.buttonStyle(.plain)
                        }
                    }
                }
                ActionButton(title: workout.log.sets.isEmpty ? "Close" : "Save workout", icon: "checkmark") {
                    Task { await workout.save() }
                }
                Button { added = SetID(id: workout.addByHand()) } label: {
                    Label("Add a set", systemImage: "plus").recorderControl()
                }
                .buttonStyle(.plain)
                if !workout.log.sets.isEmpty {
                    Button { discarding = true } label: { Text("Discard").recorderControl() }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
        }
    }

    private var header: some View {
        let total = workout.log.total(eachSide: workout.eachSide)
        return VStack(alignment: .leading, spacing: 6) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) {
                if let start = workout.startedAt, let end = workout.endedAt {
                    tile("\(max(1, Int(end.timeIntervalSince(start) / 60)))", "min")
                }
                tile("\(workout.log.sets.count)", workout.log.sets.count == 1 ? "set" : "sets")
                if total.reps > 0 { tile(total.reps.formatted(), "reps") }
                if total.pounds > 0 { tile(Int(total.pounds).formatted(), "lb lifted") }
            }
            if let health = workout.health {
                Vitals(health: health, pulse: false).font(.caption).foregroundStyle(.secondary)
            }
            if let first = workout.log.sets.first(where: \.needsCheck) {
                let names = Set(workout.log.sets.filter(\.needsCheck).map(\.exercise)).count
                Button { editing = SetID(id: first.id) } label: {
                    Label(names == 1 ? "Check 1 name" : "Check \(names) names", systemImage: "questionmark.circle.fill")
                        .recorderControl(ink: .orange)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func tile(_ value: String, _ unit: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(value).font(.system(.title3, design: .rounded, weight: .semibold)).monospacedDigit()
            Text(unit).font(.caption2).foregroundStyle(.secondary)
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func row(_ set: LoggedSet) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 6) {
                Text("\(workout.log.number(of: set))").foregroundStyle(.secondary)
                Text((set.reps == 1 ? "1 rep" : "\(set.reps) reps") + (workout.isEachSide(set) ? " a side" : ""))
                Spacer(minLength: 4)
                Text(set.load?.display ?? "Add weight").foregroundStyle(set.load == nil ? .secondary : .primary)
                if set.needsCheck { Image(systemName: "questionmark.circle.fill").foregroundStyle(.orange) }
            }
            if let effort = set.effort { Text(effort).font(.caption2).foregroundStyle(.secondary) }
        }
        .font(.footnote).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
        .padding(.horizontal, 10).padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 32)
        .background(RecorderStyle.surface, in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }
}

private extension View {
    /// Pinching twice answers without touching the screen, on watches that support it.
    @ViewBuilder func doubleTap() -> some View {
        if #available(watchOS 11, *) { handGestureShortcut(.primaryAction) } else { self }
    }
}
