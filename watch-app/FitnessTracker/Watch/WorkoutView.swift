import SwiftUI
import HealthKit

struct WeightView: View {
    @State private var entry: Double
    private let maxWeight = 3500.0
    @FocusState private var focused: Bool
    let startAfter: Bool
    let save: (Load) -> Void

    init(initial: Load, startAfter: Bool, save: @escaping (Load) -> Void) {
        _entry = State(initialValue: initial.pounds.weight)
        self.startAfter = startAfter
        self.save = save
    }

    private var weight: Double { (entry * 2).rounded() / 2 }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 2) {
                adjustment("minus", amount: -1)
                Text(weight == 0 ? "Bodyweight" : "\(weight.formatted()) lb")
                    .font(.system(.title2, design: .rounded, weight: .medium))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.58)
                    .frame(maxWidth: .infinity)
                adjustment("plus", amount: 1)
            }
            .focusable()
            .focused($focused)
            .digitalCrownRotation($entry, from: 0, through: maxWeight, by: 2.5,
                                  sensitivity: .medium, isContinuous: false, isHapticFeedbackEnabled: true)
            .onAppear { focused = true }

            ActionButton(title: startAfter ? "Start set" : "Done", icon: startAfter ? "play.fill" : "checkmark") {
                save(Load(weight: weight))
            }
        }
        .padding(.horizontal, 7)
        .navigationTitle("Weight")
    }

    private func adjustment(_ symbol: String, amount: Double) -> some View {
        Button {
            entry = min(maxWeight, max(0, weight + amount))
        } label: {
            Image(systemName: symbol)
                .frame(width: 36, height: 36)
                .background(RecorderStyle.surface, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(amount < 0 ? "Decrease weight" : "Increase weight")
    }
}

struct WorkoutView: View {
    @ObservedObject var recorder: MotionRecorder
    @ObservedObject private var sync = RecordingSync.shared
    @Environment(\.dismiss) private var dismiss
    @AppStorage("heartRate") private var heartRate = false
    @AppStorage("restTarget") private var restTarget = 90
    @AppStorage("repTaps") private var repTaps = false
    @AppStorage("saveToHealth") private var saveToHealth = true
    @State private var newParticipant: UUID?
    @State private var custom = ""
    @State private var feedback = ""
    @State private var forgetting = false
    @State private var warning: String?

    var body: some View {
        List {
            Group {
                Section("Alerts") {
                    Picker("Rest over after", selection: $restTarget) {
                        Text("Off").tag(0)
                        ForEach([45, 60, 90, 120, 180, 240], id: \.self) { Text("\($0) s").tag($0) }
                    }
                    .onChange(of: restTarget) { _, _ in LiveWorkout.shared.refreshRestPreference() }
                    Toggle("Tap every rep", isOn: $repTaps)
                    Text("One strong tap: set logged. Two: check the name. Three: rest is over. Four: tracking stopped.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Section("Apple Health") {
                    Toggle("Save workouts", isOn: $saveToHealth)
                    Text("Counts toward your Fitness rings.").font(.caption2).foregroundStyle(.secondary)
                }
                Section("Session · \(recorder.workout.id.uuidString.prefix(6))") {
                    if let end = recorder.workout.lastEnd {
                        HStack {
                            Text("Rest")
                            Spacer()
                            Text(end, style: .timer).monospacedDigit()
                        }
                    }
                    Button("New workout") { newParticipant = recorder.workout.participant }
                }
                Section("Participant") {
                    ForEach(recorder.participants, id: \.self) { person in
                        Button {
                            if person != recorder.workout.participant { newParticipant = person }
                        } label: {
                            HStack {
                                Text(String(person.uuidString.prefix(6)))
                                Spacer()
                                if person == recorder.workout.participant { Image(systemName: "checkmark") }
                            }
                        }
                    }
                    Button("Add participant") { newParticipant = UUID() }
                }
                Section("My exercises") {
                    TextField("Exercise name", text: $custom)
                    Button("Add exercise") {
                        if recorder.addExercise(custom) {
                            custom = ""
                            feedback = "Added. Select it in Data Collection and turn on Teach watch when saving a set."
                        } else {
                            feedback = "Use a unique name starting with a letter, up to 36 letters, numbers, spaces or hyphens."
                        }
                    }
                    if !feedback.isEmpty { Text(feedback).font(.caption) }
                    ForEach(recorder.memory.examples.keys.sorted(), id: \.self) { name in
                        Text("\(name) · \(recorder.memory.examples[name]?.count ?? 0) sets").font(.caption)
                    }
                    if !recorder.memory.examples.isEmpty {
                        Button("Forget examples", role: .destructive) { forgetting = true }
                            .confirmationDialog("Clear learning for this participant? Names and workouts stay.", isPresented: $forgetting) {
                                Button("Forget", role: .destructive) { recorder.forgetExamples() }
                            }
                    }
                }
                Section("Data Collection") {
                    Button {
                        if heartRate {
                            heartRate = false
                        } else {
                            Task {
                                do {
                                    try await HeartRate.requestAccess()
                                    heartRate = true
                                } catch { warning = error.localizedDescription }
                            }
                        }
                    } label: {
                        LabeledContent("Heart rate in CSV", value: heartRate ? "On" : "Off")
                    }
                    .disabled(!HKHealthStore.isHealthDataAvailable())
                    Text("Adds heart rate readings to exported files. Turns off rep taps, which disturb the sensor.")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Section("iPhone sync") {
                    Text("\(sync.pendingCount) awaiting delivery")
                    if let error = sync.error { Text(error).font(.caption) }
                    Button("Retry pending") { sync.sendPending(retry: true) }
                    Button("Resend all") { sync.sendPending(resendAll: true) }
                }
            }
            .recorderRow()
        }
        .confirmationDialog("Start a new workout?", isPresented: Binding(
            get: { newParticipant != nil }, set: { if !$0 { newParticipant = nil } }
        ), titleVisibility: .visible, presenting: newParticipant) { person in
            Button("Start new workout") {
                if person != recorder.workout.participant { heartRate = false }
                recorder.newWorkout(for: person)
                dismiss()
            }
        } message: { _ in Text("Set numbers and rest will reset. Saved recordings stay on the watch.") }
        .alert("Heart rate", isPresented: Binding(get: { warning != nil }, set: { _ in warning = nil })) {
            Button("OK") {}
        } message: { Text(warning ?? "") }
    }
}
