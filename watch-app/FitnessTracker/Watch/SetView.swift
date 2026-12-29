import SwiftUI

struct SetView: View {
    static let exercises = [
        "Bicep Curl", "Tricep Pushdowns", "Overhead Tricep Extensions",
        "Tricep Extensions", "Lateral Raise", "Shoulder Press",
        "Lat Pulldowns", "Lat Rows", "Chest Press", "Bench Press",
        "Chest Flies", "Incline Chest Press", "Ab Crunches",
        "Rear Delt Flies", "Pull Ups", "Squats", "Deadlifts", "Front Raise",
        "Skull Crushers", "Tricep Kickbacks", "Wall Balls", "Box Jumps"
    ] + RepCounters.additional.filter { !["Squats", "Chest Press"].contains($0) }
    private static let otherActivities = ["Rest", "Walking"]

    private enum Sheet: String, Identifiable {
        case exercise, weight, firstSet, workout
        var id: String { rawValue }
    }

    @AppStorage("autoDetect") private var automatic = true
    private var activities: [String] { [AutoDetector.mode] + Self.exercises + recorder.library.names + Self.otherActivities }
    @AppStorage("collectionExercise") private var selection = "Bicep Curl"
    @FocusState private var crownFocused: Bool
    @State private var sheet: Sheet?
    @StateObject private var recorder: MotionRecorder
    @StateObject private var live: LiveWorkout

    init() {
        let recorder = MotionRecorder()
        _recorder = StateObject(wrappedValue: recorder)
        _live = StateObject(wrappedValue: LiveWorkout(recorder: recorder))
    }

    @Environment(\.scenePhase) private var phase
    @AppStorage("heartRate") private var heartRate = false

    private var isLift: Bool { Self.exercises.contains(selection) || recorder.library.names.contains(selection) }

    var body: some View {
        Group {
            if live.phase != .idle {
                LiveWorkoutView(workout: live, exercises: Self.exercises + recorder.library.names)
            } else if recorder.preparing {
                VStack {
                    ProgressView("Starting workout…")
                    Button("Cancel") { recorder.cancelStart() }
                }
            } else if let set = recorder.pending {
                ReviewView(recorder: recorder, set: set)
            } else if let start = recorder.startedAt {
                progress(since: start)
            } else {
                home
            }
        }
        .recorderPage()
        .sheet(item: $sheet) { page in
            Group {
                switch page {
                case .exercise:
                    exerciseList
                case .weight, .firstSet:
                    WeightView(initial: recorder.load(for: selection) ?? Load(), startAfter: page == .firstSet) {
                        recorder.remember($0, for: selection)
                        sheet = nil
                        if page == .firstSet {
                            recorder.start(exercise: selection, load: $0, heartRate: heartRate)
                        }
                    }
                case .workout:
                    WorkoutView(recorder: recorder)
                }
            }
            .recorderPage()
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { recorder.cancelStart(); live.cancelStart() }
            if phase == .active { RecordingSync.shared.sendPending() }
        }
        .onChange(of: activities, initial: true) {
            if !activities.contains(selection) { selection = "Bicep Curl"; automatic = true }
        }
        .alert("Recorder", isPresented: Binding(get: { recorder.message != nil }, set: { _ in recorder.message = nil })) {
            Button("OK") {}
        } message: { Text(recorder.message ?? "") }
        .alert("Workout", isPresented: Binding(get: { live.message != nil }, set: { _ in live.message = nil })) {
            Button("OK") {}
        } message: { Text(live.message ?? "") }
    }

    private var activityIndex: Binding<Int> {
        Binding {
            automatic ? 0 : (activities.firstIndex(of: selection) ?? 1)
        } set: { index in
            guard sheet == nil, recorder.startedAt == nil, !recorder.preparing,
                  recorder.pending == nil, activities.indices.contains(index) else { return }
            choose(activities[index])
        }
    }

    private func choose(_ name: String) {
        automatic = name == AutoDetector.mode
        if !automatic { selection = name }
    }

    // Keep a single focus target as the mode changes beneath the dial.
    private var home: some View {
        let weight = recorder.load(for: selection)
        let needsWeight = isLift && weight == nil
        return VStack(spacing: 6) {
            Button { sheet = .exercise } label: {
                VStack(spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "digitalcrown.horizontal.arrow.clockwise")
                        Text(automatic ? "Turn for exercises" : "Data Collection")
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    Text(automatic ? AutoDetector.mode : selection)
                        .font(.system(.title3, design: .rounded, weight: .bold))
                        .foregroundStyle(.green)
                        .lineLimit(2)
                        .minimumScaleFactor(0.65)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                        .contentTransition(.numericText())
                }
                .frame(height: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose exercise")
            .accessibilityValue(automatic ? AutoDetector.mode : selection)
            HStack(spacing: 6) {
                if automatic {
                    Button("Data Collection") { automatic = false }
                        .font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(RecorderStyle.surface, in: Capsule())
                } else if isLift {
                    Button(weight?.display ?? "Weight") { sheet = .weight }
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1).minimumScaleFactor(0.72)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(RecorderStyle.surface, in: Capsule())
                        .accessibilityHint("Set weight in pounds")
                }
                Button { sheet = .workout } label: {
                    HStack(spacing: 4) {
                        if !automatic {
                            Text(isLift ? "Set \(recorder.workout.nextSet(for: selection))" : "Session")
                        }
                        Image(systemName: "ellipsis")
                    }
                    .font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                    .frame(minWidth: 40, maxWidth: automatic ? 44 : .infinity, minHeight: 36)
                    .background(RecorderStyle.surface, in: Capsule())
                }
                .accessibilityLabel("Session settings")
            }
            .buttonStyle(.plain)
            ActionButton(title: automatic ? "Start workout" : "Start set", icon: "play.fill") {
                if automatic {
                    live.start(heartRate: heartRate)
                } else if needsWeight {
                    sheet = .firstSet
                } else {
                    recorder.start(exercise: selection, load: isLift ? weight : nil, heartRate: heartRate)
                }
            }
        }
        .padding(.horizontal, 8)
        .focusable()
        .focused($crownFocused)
        .digitalCrownRotation(detent: activityIndex, from: 0, through: activities.count - 1,
                              by: 1, sensitivity: .medium, isContinuous: false,
                              isHapticFeedbackEnabled: true)
        .onAppear { crownFocused = true }
        .onChange(of: sheet) { _, page in crownFocused = page == nil }
        .onChange(of: phase) { _, state in
            if state == .active && sheet == nil { crownFocused = true }
        }
    }

    private var exerciseList: some View {
        CrownChoice(title: "Exercise", options: activities,
                    current: automatic ? AutoDetector.mode : selection) { name in
            choose(name)
            sheet = nil
        }
    }

    private func progress(since start: Date) -> some View {
        VStack(spacing: 12) {
            VStack(spacing: 2) {
                Text(selection)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .fixedSize(horizontal: false, vertical: true)
                if let reps = recorder.liveReps {
                    Text(reps == 1 ? "1 rep" : "\(reps) reps")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .foregroundStyle(.green)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .contentTransition(.numericText())
                }
                Text(start, style: .timer)
                    .font(.system(recorder.liveReps == nil ? .title : .headline, design: .rounded, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                if recorder.liveReps == nil || recorder.count == 0 {
                    Text((recorder.count ?? 0) == 0 ? "Waiting for motion…" : "\(recorder.count ?? 0) samples")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, maxHeight: 96)
            ActionButton(title: "End set", icon: "stop.fill") { recorder.stop() }
        }
        .padding(.horizontal, 8)
    }
}

/// A sheet owns Crown focus until dismissed. Scrolling only updates a draft.
struct CrownChoice: View {
    let title: String
    let options: [String]
    let confirm: (String) -> Void
    @State private var draft: String
    @FocusState private var focused: Bool

    init(title: String, options: [String], current: String?, confirm: @escaping (String) -> Void) {
        self.title = title
        self.options = options
        self.confirm = confirm
        _draft = State(initialValue: current.flatMap { options.contains($0) ? $0 : nil } ?? options[0])
    }

    var body: some View {
        VStack(spacing: 4) {
            Picker(title, selection: $draft) {
                ForEach(options, id: \.self) { option in
                    Text(option).lineLimit(2).minimumScaleFactor(0.65).tag(option)
                }
            }
            .pickerStyle(.wheel)
            .focused($focused)
            .onAppear { focused = true }
            ActionButton(title: "Done", icon: "checkmark") { confirm(draft) }
        }
        .padding(.horizontal, 6)
        .recorderPage()
    }
}

struct ActionButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).font(.footnote)
                Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(.white, in: Capsule())
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    SetView()
}

enum RecorderStyle {
    static let surface = Color(white: 0.13)
}

extension View {
    func recorderPage() -> some View {
        self
            .foregroundStyle(.white)
            .tint(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black.ignoresSafeArea())
    }

    func recorderRow() -> some View {
        listRowBackground(RoundedRectangle(cornerRadius: 16).fill(RecorderStyle.surface))
    }

    func recorderControl(selected: Bool = false) -> some View {
        self
            .font(.subheadline.weight(.medium))
            .foregroundStyle(selected ? .black : .white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 38)
            .background(selected ? Color.white : RecorderStyle.surface, in: Capsule())
    }
}
