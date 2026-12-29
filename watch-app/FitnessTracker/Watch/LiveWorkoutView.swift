import SwiftUI

/// The whole hands-free workout. The screen follows what the wrist is doing.
struct LiveWorkoutView: View {
    @ObservedObject var workout: LiveWorkout
    let exercises: [String]
    @State private var page = 1
    @State private var ending = false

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
                controls.tag(0)
                Group {
                    if workout.live.start != nil {
                        lifting
                    } else if let set = workout.sets.last {
                        RestView(workout: workout, set: set, exercises: exercises)
                    } else {
                        ready
                    }
                }
                .tag(1)
            }
            .tabViewStyle(.page)
        case .summary:
            SummaryView(workout: workout, exercises: exercises)
        }
    }

    private var ready: some View {
        VStack(spacing: 6) {
            Image(systemName: "figure.strengthtraining.traditional").font(.largeTitle).foregroundStyle(.green)
            Text("Start lifting").font(.system(.title3, design: .rounded, weight: .bold))
            Text("Sets and reps are tracked for you. Swipe right to end.")
                .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.horizontal, 8)
    }

    private var lifting: some View {
        VStack(spacing: 2) {
            Text(workout.live.exercise ?? "Identifying…")
                .font(.headline).foregroundStyle(workout.live.exercise == nil ? .secondary : .primary)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text("\(workout.live.reps)")
                .font(.system(size: 76, weight: .bold, design: .rounded))
                .foregroundStyle(.green).monospacedDigit()
                .contentTransition(.numericText())
                .accessibilityLabel("\(workout.live.reps) reps")
            if let start = workout.liveStart {
                Text(start, style: .timer).font(.headline).monospacedDigit()
            }
            if let name = workout.live.exercise {
                let number = workout.sets.filter { $0.exercise == name }.count + 1
                Text(["Set \(number)", workout.load(for: name)?.display].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: workout.live.reps)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if let start = workout.startedAt {
                Text(start, style: .timer).font(.title2).monospacedDigit()
            }
            Text(workout.sets.count == 1 ? "1 set" : "\(workout.sets.count) sets").foregroundStyle(.secondary)
            ActionButton(title: "End workout", icon: "stop.fill") { ending = true }
        }
        .padding(.horizontal, 8)
        .confirmationDialog("End this workout?", isPresented: $ending) {
            Button("End workout") {
                page = 1
                workout.end()
            }
        }
    }
}

/// Shown between sets. Every control is optional.
private struct RestView: View {
    @ObservedObject var workout: LiveWorkout
    let set: LoggedSet
    let exercises: [String]

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                if let rest = workout.restStart {
                    Text("Rest").font(.caption).foregroundStyle(.secondary)
                    Text(rest, style: .timer)
                        .font(.system(.largeTitle, design: .rounded, weight: .bold)).monospacedDigit()
                }
                SetCard(workout: workout, set: set, exercises: exercises)
            }
            .padding(.horizontal, 6)
        }
    }
}

/// One finished set. Asks for a name only when the watch is not sure.
private struct SetCard: View {
    private enum Edit: String, Identifiable { case name, reps, weight; var id: String { rawValue } }

    @ObservedObject var workout: LiveWorkout
    let set: LoggedSet
    let exercises: [String]
    @State private var edit: Edit?

    var body: some View {
        VStack(spacing: 6) {
            if set.unsure {
                Text("Which exercise?").font(.subheadline.weight(.semibold))
                ForEach(set.choices, id: \.self) { name in
                    Button { workout.rename(set.id, to: name) } label: { Text(name).recorderControl() }
                }
                Button { edit = .name } label: { Text("Something else").recorderControl() }
            } else {
                Button { edit = .name } label: { Text(set.exercise ?? "").recorderControl() }
            }
            HStack(spacing: 6) {
                Button { edit = .reps } label: { Text(set.reps == 1 ? "1 rep" : "\(set.reps) reps").recorderControl() }
                if set.exercise != nil {
                    Button { edit = .weight } label: { Text(set.load?.display ?? "Weight").recorderControl() }
                }
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .buttonStyle(.plain)
        .sheet(item: $edit) { page in
            switch page {
            case .name:
                CrownChoice(title: "Exercise", options: set.choices + exercises.filter { !set.choices.contains($0) },
                            current: set.exercise) {
                    workout.rename(set.id, to: $0)
                    edit = nil
                }
            case .reps:
                CrownChoice(title: "Reps", options: (0...200).map(String.init), current: String(set.reps)) {
                    if let reps = Int($0) { workout.setReps(reps, for: set.id) }
                    edit = nil
                }
            case .weight:
                WeightView(initial: set.load ?? Load(), startAfter: false) {
                    workout.setLoad($0, for: set.id)
                    edit = nil
                }
                .recorderPage()
            }
        }
    }
}

private struct SummaryView: View {
    @ObservedObject var workout: LiveWorkout
    let exercises: [String]
    @State private var discarding = false

    private var unnamed: Int { workout.sets.filter(\.unsure).count }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("Workout").font(.system(.title3, design: .rounded, weight: .bold))
                if workout.sets.isEmpty { Text("No sets found.").foregroundStyle(.secondary) }
                if unnamed > 0 {
                    Text(unnamed == 1 ? "1 set needs a name or it won't be saved."
                         : "\(unnamed) sets need a name or they won't be saved.")
                        .font(.caption).foregroundStyle(.orange)
                }
                ForEach(workout.sets) { set in
                    VStack(spacing: 6) {
                        SetCard(workout: workout, set: set, exercises: exercises)
                        Button("Remove set") { workout.remove(set.id) }
                            .font(.caption).foregroundStyle(.secondary).buttonStyle(.plain)
                    }
                    Divider()
                }
                if workout.saving {
                    ProgressView()
                } else {
                    ActionButton(title: workout.sets.isEmpty ? "Close" : "Save workout", icon: "checkmark") {
                        Task { await workout.save() }
                    }
                    if !workout.sets.isEmpty {
                        Button { discarding = true } label: { Text("Discard").recorderControl() }.buttonStyle(.plain)
                    }
                }
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 6)
            .disabled(workout.saving)
        }
        .confirmationDialog("Discard this workout?", isPresented: $discarding) {
            Button("Discard", role: .destructive) { workout.discard() }
        }
    }
}
