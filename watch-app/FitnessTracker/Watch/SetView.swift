import SwiftUI

struct SetView: View {
    static let exercises = [
        "Bicep Curl", "Tricep Pushdowns", "Overhead Tricep Extensions",
        "Tricep Extensions", "Lateral Raise", "Shoulder Press",
        "Lat Pulldowns", "Lat Rows", "Chest Press", "Bench Press",
        "Chest Flies", "Incline Chest Press", "Ab Crunches",
        "Rear Delt Flies", "Pull Ups", "Squats"
    ]
    private static let otherActivities = ["Rest", "Walking"]

    private enum Sheet: String, Identifiable {
        case exercise, weight, firstSet, workout
        var id: String { rawValue }
    }

    @AppStorage("autoDetect") private var automatic = true
    @State private var selection = exercises[0]
    @State private var sheet: Sheet?
    @StateObject private var recorder = MotionRecorder()
    @Environment(\.scenePhase) private var phase
    @AppStorage("heartRate") private var heartRate = false

    private var isLift: Bool { Self.exercises.contains(selection) }

    var body: some View {
        Group {
            if recorder.preparing {
                VStack {
                    ProgressView("Starting workout…")
                    Button("Cancel") { recorder.cancelStart() }
                }
            } else if let set = recorder.pending {
                ReviewView(recorder: recorder, set: set)
            } else if let start = recorder.startedAt {
                progress(since: start)
            } else if automatic {
                VStack(spacing: 8) {
                    Label("Auto Detect", systemImage: "waveform")
                        .font(.headline).foregroundStyle(.green)
                    Text("One exercise per set")
                        .font(.caption).foregroundStyle(.secondary)
                    ActionButton(title: "Start set", icon: "play.fill") {
                        recorder.start(exercise: AutoDetector.mode, load: nil, heartRate: heartRate)
                    }
                    HStack {
                        Button("Data Collection") { automatic = false }
                            .font(.caption).lineLimit(1).minimumScaleFactor(0.7)
                        Button { sheet = .workout } label: { Image(systemName: "ellipsis") }
                            .accessibilityLabel("Session settings")
                    }
                }
                .padding(.horizontal, 6)
            } else {
                setup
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
            if phase == .background && recorder.preparing { recorder.cancelStart() }
            if phase == .active { RecordingSync.shared.sendPending() }
        }
        .alert("Recorder", isPresented: Binding(get: { recorder.message != nil }, set: { _ in recorder.message = nil })) {
            Button("OK") {}
        } message: { Text(recorder.message ?? "") }
    }

    private var setup: some View {
        let weight = recorder.load(for: selection)
        let needsWeight = isLift && weight == nil
        return VStack(spacing: 8) {
            Button {
                sheet = .exercise
            } label: {
                HStack(spacing: 6) {
                    Text(selection)
                        .font(.system(.title3, design: .rounded, weight: .semibold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.62)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 5)
                .frame(maxHeight: 55)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Choose exercise")
            .accessibilityValue(selection)

            HStack(spacing: 6) {
                if isLift {
                    Button { sheet = .weight } label: {
                        Text(weight?.display ?? "Weight")
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.72)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .background(RecorderStyle.surface, in: Capsule())
                    }
                    .accessibilityHint("Set weight in pounds")
                }
                Button { sheet = .workout } label: {
                    HStack(spacing: 4) {
                        if isLift {
                            Text("Set \(recorder.workout.nextSet(for: selection))")
                        } else {
                            Text("Session")
                        }
                        Image(systemName: "ellipsis")
                    }
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 7)
                    .frame(minHeight: 36)
                    .background(RecorderStyle.surface, in: Capsule())
                }
                .accessibilityHint("Session and participant settings")
            }
            .buttonStyle(.plain)

            ActionButton(title: "Start set", icon: "play.fill") {
                if needsWeight {
                    sheet = .firstSet
                } else {
                    recorder.start(exercise: selection, load: isLift ? weight : nil, heartRate: heartRate)
                }
            }
        }
        .padding(.horizontal, 8)
    }

    private var exerciseList: some View {
        List {
            Button { automatic = true; sheet = nil } label: {
                Label("Auto Detect", systemImage: "waveform").foregroundStyle(.green)
            }
            Section("Exercise") { exerciseRows(Self.exercises) }
            Section("Other activities") { exerciseRows(Self.otherActivities) }
        }
    }

    private func exerciseRows(_ names: [String]) -> some View {
        ForEach(names, id: \.self) { name in
            Button {
                selection = name
                sheet = nil
            } label: {
                HStack {
                    Text(name)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if selection == name {
                        Spacer()
                        Image(systemName: "checkmark")
                    }
                }
                .foregroundStyle(.white)
            }
            .recorderRow()
            .accessibilityAddTraits(selection == name ? .isSelected : [])
        }
    }

    private func progress(since start: Date) -> some View {
        VStack(spacing: 12) {
            VStack(spacing: 2) {
                Text(automatic ? (recorder.detectedExercise ?? "Detecting…") : selection)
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
                    Text(automatic ? ((recorder.count ?? 0) < 350 ? "Keep moving" : "Review after set") :
                         (recorder.count ?? 0) == 0 ? "Waiting for motion…" : "\(recorder.count ?? 0) samples")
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
