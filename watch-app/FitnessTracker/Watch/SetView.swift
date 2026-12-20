import SwiftUI

struct SetView: View {
    private let exercises = ["Biceps curl", "Shoulder press", "Bench press", "Rest", "Walking"]

    @State private var selection = "Biceps curl"
    @State private var startedAt: Date?

    var body: some View {
        VStack(spacing: 8) {
            if let startedAt = startedAt {
                Text(selection)
                    .font(.headline)
                Text(startedAt, style: .timer)
                    .font(.title.monospacedDigit())
                    .foregroundStyle(.mint)
                Button("End set") {
                    self.startedAt = nil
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
                    startedAt = Date()
                }
                .tint(.mint)
            }
        }
        .buttonStyle(.borderedProminent)
    }
}
