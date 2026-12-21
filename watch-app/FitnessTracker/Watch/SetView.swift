import SwiftUI

struct SetView: View {
    private static let exercises = [
        "Bicep Curl", "Tricep Pushdowns", "Overhead Tricep Extensions",
        "Tricep Extensions", "Lateral Raise", "Shoulder Press",
        "Lat Pulldowns", "Lat Rows", "Chest Press", "Bench Press",
        "Chest Flies", "Incline Chest Press", "Ab Crunches",
        "Rear Delt Flies", "Pull Ups", "Squats"
    ]
    private static let otherActivities = ["Rest", "Walking"]

    @State private var selection = exercises[0]
    @State private var choosingExercise = false
    @StateObject private var recorder = MotionRecorder()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: recorder.startedAt == nil ? 18 : 12) {
            if let startedAt = recorder.startedAt {
                setProgress(since: startedAt)
            } else {
                exercisePicker
            }

            setButton
        }
        .padding(.horizontal, 8)
        .foregroundStyle(.white)
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $choosingExercise) {
            exerciseList
        }
        .onChange(of: phase) { _, phase in
            if phase == .background { recorder.stop() }
        }
        .alert("Set summary", isPresented: $recorder.showSummary) {
            Button("OK") {}
        } message: {
            Text(recorder.summary)
        }
    }

    private var exercisePicker: some View {
        Button {
            choosingExercise = true
        } label: {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("EXERCISE")
                        .font(.caption2.weight(.semibold))
                        .tracking(1.3)
                        .foregroundStyle(.secondary)
                    Text(selection)
                        .font(.system(.title3, design: .rounded, weight: .semibold))
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)
                        .multilineTextAlignment(.leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(maxHeight: 96)
            .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Choose exercise")
        .accessibilityValue(selection)
    }

    private var exerciseList: some View {
        ScrollViewReader { proxy in
            List {
                Section("Exercise") {
                    exerciseRows(Self.exercises)
                }
                Section("Other activities") {
                    exerciseRows(Self.otherActivities)
                }
            }
            .background(Color.black.ignoresSafeArea())
            .onAppear {
                proxy.scrollTo(selection, anchor: .center)
            }
        }
    }

    private func exerciseRows(_ names: [String]) -> some View {
        ForEach(names, id: \.self) { name in
            Button {
                selection = name
                choosingExercise = false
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
            .accessibilityAddTraits(selection == name ? .isSelected : [])
        }
    }

    private func setProgress(since start: Date) -> some View {
        VStack(spacing: 2) {
            Text(selection)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
            Text(start, style: .timer)
                .font(.system(.title, design: .rounded, weight: .medium))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Text(recorder.count.map { "\($0) samples" } ?? "Timer only")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: 96)
    }

    private var setButton: some View {
        let isRecording = recorder.startedAt != nil
        return Button {
            if isRecording {
                recorder.stop()
            } else {
                recorder.start(label: selection)
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: isRecording ? "stop.fill" : "play.fill")
                    .font(.footnote)
                Text(isRecording ? "End set" : "Start set")
                    .font(.headline)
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
