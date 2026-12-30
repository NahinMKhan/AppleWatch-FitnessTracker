import SwiftUI

/// The whole hands-free workout. The screen follows what the wrist is doing.
struct LiveWorkoutView: View {
    @ObservedObject var workout: LiveWorkout
    let exercises: [String]
    @State private var page = 1
    @State private var added: SetID?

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
                Group {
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
            }
            .tabViewStyle(.page)
            .sheet(item: $added) { SetEditor(workout: workout, id: $0.id, exercises: exercises) }
        case .summary:
            SummaryView(workout: workout, exercises: exercises)
        }
    }

    private var ready: some View {
        VStack(spacing: 6) {
            Image(systemName: "figure.strengthtraining.traditional").font(.largeTitle).foregroundStyle(.green)
            Text("Start lifting").font(.system(.title3, design: .rounded, weight: .bold))
            Text(workout.live.sensing ? "Looks like a set…" : workout.live.otherWrist ? "Worn on the other arm?"
                 : "Sets and reps are tracked for you. Swipe right for controls.")
                .font(.caption).foregroundStyle(workout.live.sensing ? .green : .secondary).multilineTextAlignment(.center)
            WristHint(workout: workout)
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
            Text(since, style: .timer).font(.headline).monospacedDigit()
            Text("Restarting the sensors. If this stays, restart the watch.")
                .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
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

private struct LiftingView: View {
    @ObservedObject var workout: LiveWorkout

    var body: some View {
        VStack(spacing: 2) {
            Text(workout.live.exercise ?? "Identifying…")
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .foregroundStyle(workout.live.exercise == nil ? .secondary : .primary)
                .lineLimit(1).minimumScaleFactor(0.6).layoutPriority(1)
            Text("\(workout.live.reps)")
                .font(.system(size: 72, weight: .bold, design: .rounded))
                .foregroundStyle(.green).monospacedDigit()
                .contentTransition(.numericText())
                .accessibilityLabel("\(workout.live.reps) reps")
            HStack(spacing: 8) {
                if let start = workout.liveStart {
                    Text(start, style: .timer).monospacedDigit().fixedSize()
                }
                if let detail { Text(detail).foregroundStyle(.secondary) }
            }
            .font(.footnote.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            if let target { Text(target).font(.footnote).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7) }
        }
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: workout.live.reps)
    }

    /// The same set last time, to know what to beat.
    private var target: String? {
        guard let name = workout.live.exercise else { return nil }
        return workout.lastTime(name, set: workout.log.sets.filter { $0.exercise == name }.count + 1)
    }

    private var detail: String? {
        guard let name = workout.live.exercise else { return nil }
        let earlier = workout.log.sets.filter { $0.exercise == name }
        return ["Set \(earlier.count + 1)", earlier.last?.load?.display].compactMap { $0 }.joined(separator: " · ")
    }
}

private struct ControlsView: View {
    @ObservedObject var workout: LiveWorkout
    let add: () -> Void
    @State private var ending = false

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let start = workout.startedAt {
                    Text(start, style: .timer)
                        .font(.system(.title, design: .rounded, weight: .semibold)).monospacedDigit()
                }
                HStack(spacing: 10) {
                    Text(workout.log.sets.count == 1 ? "1 set" : "\(workout.log.sets.count) sets")
                    if let health = workout.health { Vitals(health: health) }
                }
                .font(.caption).foregroundStyle(.secondary)
                if let health = workout.health { Paused(health: health) }
                ActionButton(title: "End workout", icon: "stop.fill") { ending = true }
                Button(action: add) {
                    Label("Add a set", systemImage: "plus").recorderControl()
                }
                .buttonStyle(.plain)
                Text("For leg press and other lifts that keep your wrist still.")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button { workout.switchWrist() } label: {
                    Label(workout.rightWrist ? "Right wrist" : "Left wrist", systemImage: "arrow.left.arrow.right").recorderControl()
                }
                .buttonStyle(.plain)
                Text("Tap if someone wears the watch on the other wrist.")
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 8)
        }
        .confirmationDialog("End this workout?", isPresented: $ending) {
            Button("End workout") { workout.end() }
        }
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

    var body: some View {
        ScrollView {
            VStack(spacing: 5) {
                if let health = workout.health { Paused(health: health) }
                WristHint(workout: workout)
                header
                SetFields(workout: workout, set: set, exercises: exercises)
                Button("Remove set") { removing = true }
                    .font(.caption).foregroundStyle(.secondary).buttonStyle(.plain).padding(.top, 8)
            }
            .padding(.horizontal, 6)
        }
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

    private static let times = [0, 30, 45, 60, 75, 90, 120, 150, 180, 240, 300]
    private static func name(_ seconds: Int) -> String {
        seconds == 0 ? "No alert" : Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond))
    }

    private var header: some View {
        HStack(spacing: 4) {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if workout.live.sensing {
                        Label("New set…", systemImage: "waveform").foregroundStyle(.green)
                    } else if set.needsCheck {
                        Label("Which one?", systemImage: "questionmark.circle.fill").foregroundStyle(.orange)
                    } else {
                        Label("Set \(workout.log.number(of: set))", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
                .font(.caption.weight(.semibold))
                if !set.needsCheck, let last = workout.lastTime(set.exercise, set: workout.log.number(of: set) + 1, unit: false) {
                    Text(last).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.6)
            Spacer(minLength: 2)
            if workout.live.otherArm && workout.isEachSide(set) {
                Text("Other arm…").font(.caption.weight(.semibold)).foregroundStyle(.green)
            } else if let rest = workout.restStart {
                Button { timing = true } label: {
                    Text(rest, style: .timer)
                        .font(.system(.title2, design: .rounded, weight: .bold)).monospacedDigit().fixedSize()
                        .foregroundStyle(workout.restOver ? .green : .white)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(!set.needsCheck)      // the time belongs to the exercise, so its name comes first
                .accessibilityLabel("Rest")
                .accessibilityHint("Changes when the rest alert comes")
            }
        }
        .padding(.horizontal, 4)
    }
}

/// Repetitions, name and weight of one set, in the order they are most often wrong.
private struct SetFields: View {
    private enum Edit: String, Identifiable { case name, reps, weight, left; var id: String { rawValue } }

    @ObservedObject var workout: LiveWorkout
    let set: LoggedSet
    let exercises: [String]
    @State private var edit: Edit?

    var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 0) {
                step("minus", by: -1)
                Button { edit = .reps } label: { count }.accessibilityHint("Opens a dial for bigger changes")
                step("plus", by: 1)
            }
            if set.needsCheck { question } else { settled }
            HStack(spacing: 6) {
                if !set.needsCheck, Exercises.oneArm(set.exercise) || workout.isEachSide(set) {
                    Button { workout.toggleEachSide(set) } label: {
                        Text("Each side").recorderControl(selected: workout.isEachSide(set))
                    }
                    .accessibilityAddTraits(workout.isEachSide(set) ? .isSelected : [])
                    .accessibilityHint("One arm at a time, so the reps count twice")
                }
                Button { edit = .left } label: { Text(set.repsLeft.map { "\($0) left" } ?? "Reps left?").recorderControl() }
                    .accessibilityHint("How many more you could have done")
            }
            if let slowdown = set.slowdown { Text("Last reps \(slowdown)% slower").font(.caption2).foregroundStyle(.secondary) }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .buttonStyle(.plain)
        .sheet(item: $edit) { page in
            switch page {
            case .name:
                CrownChoice(title: "Exercise", options: choices, current: set.exercise) {
                    answer($0)
                    edit = nil
                }
            case .reps:
                CrownChoice(title: "Reps", options: (0...200).map(String.init), current: String(set.reps)) {
                    if let reps = Int($0) { workout.setReps(reps, for: set.id) }
                    edit = nil
                }
            case .left:
                CrownChoice(title: "Reps left", options: ["Not set", "0", "1", "2", "3", "4", "5+"], current: set.repsLeft ?? "Not set") {
                    workout.setRepsLeft($0 == "Not set" ? nil : $0, for: set.id)
                    edit = nil
                }
            case .weight:
                WeightView(initial: set.load ?? Load(weight: Exercises.firstWeight(set.exercise)), startAfter: false) {
                    workout.setLoad($0, for: set.id)
                    edit = nil
                }
                .recorderPage()
            }
        }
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

    /// While the watch is unsure every likely name is a button, best first, and one tap answers.
    private var question: some View {
        Group {
            Button { answer(set.exercise) } label: {
                VStack(spacing: -1) {
                    Label(set.exercise, systemImage: "checkmark")
                    Text("Tap to confirm").font(.caption2)
                }
                .fading()
                .recorderControl(selected: true, fill: .green)
            }
            .accessibilityLabel("Yes, \(set.exercise)")
            .doubleTap()
            ForEach(suggestions, id: \.self) { name in
                Button { answer(name) } label: { Text(name).recorderControl() }
            }
            Button { edit = .name } label: { Text("Something else…").recorderControl() }
            Button { edit = .weight } label: { Text(set.load?.display ?? "Add weight").recorderControl() }
        }
    }

    /// Two other names stay in reach, because the watch can be sure and wrong. They also undo a wrong tap.
    private var settled: some View {
        Group {
            HStack(spacing: 5) {
                Button { edit = .name } label: {
                    Text(set.exercise).font(long ? .footnote.weight(.medium) : .subheadline.weight(.medium))
                        .lineLimit(long ? 2 : 1).recorderControl()
                }
                Button { edit = .weight } label: { Text(weight).font(.footnote.weight(.medium)).lineLimit(2).recorderControl() }.frame(width: 64)
            }
            if !suggestions.isEmpty {
                HStack(spacing: 5) {
                    ForEach(suggestions, id: \.self) { name in
                        Button { answer(name) } label: {
                            Text(name).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(2).minimumScaleFactor(0.8)
                                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 34, maxHeight: 34)
                                .overlay(Capsule().strokeBorder(RecorderStyle.surface, lineWidth: 1.5))
                                .contentShape(Capsule())
                        }
                        .accessibilityHint("Changes the exercise")
                    }
                }
            }
        }
        .multilineTextAlignment(.center)
    }

    private var long: Bool { self.set.exercise.count > 14 }

    private var weight: String {
        guard let load = set.load else { return "Add\nweight" }
        return load.weight == 0 ? "Body\nweight" : load.display
    }

    private var suggestions: [String] { workout.suggestions(for: set) }

    private func answer(_ name: String) {
        Taps.rep()
        withAnimation(.snappy) { workout.rename(set.id, to: name) }
    }

    /// Likely names first, then today's, then the ones done most often, then the rest.
    private var choices: [String] {
        let likely = [set.exercise] + suggestions + workout.log.exercises.map(\.name) + workout.familiar
        var seen = Set<String>()
        return (likely + exercises).filter { seen.insert($0).inserted }
    }

    private func step(_ symbol: String, by amount: Int) -> some View {
        Button {
            Taps.rep()
            withAnimation(.snappy) { workout.setReps(set.reps + amount, for: set.id) }
        } label: {
            Image(systemName: symbol).font(.headline)
                .frame(width: 52, height: 44).background(RecorderStyle.surface, in: Capsule())
        }
        .accessibilityLabel(amount < 0 ? "One rep fewer" : "One rep more")
    }
}

/// Opened from the summary, or right after adding a set by hand.
private struct SetEditor: View {
    @ObservedObject var workout: LiveWorkout
    let id: UUID
    let exercises: [String]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            if let set = workout.log[id] {
                VStack(spacing: 8) {
                    Text("Set \(workout.log.number(of: set))").font(.caption).foregroundStyle(.secondary)
                    SetFields(workout: workout, set: set, exercises: exercises)
                    ActionButton(title: "Done", icon: "checkmark") { dismiss() }
                    Button("Remove set") {
                        dismiss()
                        workout.remove(id)
                    }
                    .font(.caption).foregroundStyle(.secondary).buttonStyle(.plain)
                }
                .padding(.horizontal, 6)
            }
        }
        .recorderPage()
    }
}

private struct SummaryView: View {
    @ObservedObject var workout: LiveWorkout
    let exercises: [String]
    @State private var discarding = false
    @State private var editing: SetID?

    var body: some View {
        // The navigation bar keeps scrolled rows from showing through the clock.
        NavigationStack { list.navigationTitle("Workout").navigationBarTitleDisplayMode(.inline) }
            .sheet(item: $editing) { SetEditor(workout: workout, id: $0.id, exercises: exercises) }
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
                if workout.saving {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    ActionButton(title: workout.log.sets.isEmpty ? "Close" : "Save workout", icon: "checkmark") {
                        Task { await workout.save() }
                    }
                    if !workout.log.sets.isEmpty {
                        Button { discarding = true } label: { Text("Discard").recorderControl() }.buttonStyle(.plain)
                    }
                    Button { editing = SetID(id: workout.addByHand()) } label: {
                        Label("Add a set", systemImage: "plus").recorderControl()
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 6)
            .disabled(workout.saving)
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
            if workout.log.unchecked > 0 {
                Text("Tap a set marked ? to check its name.").font(.caption).foregroundStyle(.orange)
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
    /// Slowly fades out and in, to say that this is waiting for a tap.
    func fading() -> some View { modifier(Fading()) }

    @ViewBuilder func doubleTap() -> some View {
        if #available(watchOS 11, *) { handGestureShortcut(.primaryAction) } else { self }
    }
}

private struct Fading: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.isLuminanceReduced) private var wristDown
    @State private var faint = false

    func body(content: Content) -> some View {
        content
            .opacity(faint && !wristDown ? 0.35 : 1)
            .onAppear {
                guard !still else { return }
                // Stops after about 20 seconds, so an ignored question costs no battery.
                withAnimation(.easeInOut(duration: 1).repeatCount(21, autoreverses: true)) { faint = true } completion: {
                    withAnimation { faint = false }
                }
            }
    }
}
