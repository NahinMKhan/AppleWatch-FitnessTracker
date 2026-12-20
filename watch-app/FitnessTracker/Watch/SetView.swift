import SwiftUI

struct SetView: View {
    private let exercises = ["Biceps curl", "Shoulder press", "Bench press", "Rest", "Walking"]

    @State private var selection = "Biceps curl"
    @StateObject private var recorder = MotionRecorder()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        VStack(spacing: 8) {
            if let startedAt = recorder.startedAt {
                Text(selection)
                    .font(.headline)
                Text(startedAt, style: .timer)
                    .font(.title.monospacedDigit())
                    .foregroundStyle(.mint)
                Text(recorder.count == nil ? "Timer only" : "\(recorder.count ?? 0) samples")
                    .font(.caption)
                Button("End set") {
                    recorder.stop()
                }
                .tint(.red)
            } else {
                Picker("Exercise", selection: $selection) {
                    ForEach(exercises, id: \.self) { exercise in
                        Text(exercise).tag(exercise)
                    }
                }
                .pickerStyle(.wheel)

                Button("Start set") {
                    recorder.start(label: selection)
                }
                .tint(.mint)
            }
        }
        .buttonStyle(.borderedProminent)
        .onChange(of: phase) { _, phase in
            if phase == .background { recorder.stop() }
        }
        .alert("Set summary", isPresented: $recorder.showSummary) {
            Button("OK") {}
        } message: {
            Text(recorder.summary)
        }
    }
}
