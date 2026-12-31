import SwiftUI
import HealthKit

struct WeightView: View {
    @State private var entry: Double
    private let maxWeight = 3500.0
    @FocusState private var focused: Bool
    let startAfter: Bool
    let save: (Load) -> Void
    /// Called with the weight when the dial goes away after a turn, without Done.
    let interrupted: (Load) -> Void
    @State private var open = true
    private let first: Double

    init(initial: Load, startAfter: Bool, save: @escaping (Load) -> Void, interrupted: @escaping (Load) -> Void = { _ in }) {
        first = initial.pounds.weight
        self.interrupted = interrupted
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
                open = false
                save(Load(weight: weight))
            }
        }
        .padding(.horizontal, 7)
        .navigationTitle("Weight")
        .onDisappear { if open, entry != first { interrupted(Load(weight: weight)) } }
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

/// The few settings of a workout. Everything for recording training data is one page further.
struct WorkoutView: View {
    @ObservedObject var recorder: MotionRecorder
    @Environment(\.dismiss) private var dismiss
    @AppStorage("restTarget") private var restTarget = 90
    @AppStorage("repTaps") private var repTaps = false
    @AppStorage("saveToHealth") private var saveToHealth = true

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        Picker("Rest alert", selection: $restTarget) {
                            Text("Off").tag(0)
                            ForEach([45, 60, 90, 120, 180, 240], id: \.self) {
                                Text(Duration.seconds($0).formatted(.time(pattern: .minuteSecond))).tag($0)
                            }
                        }
                        .onChange(of: restTarget) { _, _ in LiveWorkout.shared.refreshRestPreference() }
                        Toggle("Tap every rep", isOn: $repTaps)
                    }
                    Section("Try the taps") {
                        feel("Set logged", .logged)
                        feel("Check the name", .check)
                        feel("Rest is over", .restOver)
                        feel("Tracking stopped", .lost)
                    }
                    Section {
                        Toggle("Save to Apple Health", isOn: $saveToHealth)
                    } footer: { Text("Counts toward your Fitness rings.").font(.caption2) }
                    Section {
                        NavigationLink("My exercises") { MyExercises(recorder: recorder) }
                        NavigationLink("Advanced") { Advanced(recorder: recorder) { dismiss() } }
                    }
                }
                .recorderRow()
            }
            .navigationTitle("Settings")
        }
    }

    private func feel(_ name: String, _ taps: Taps) -> some View {
        Button { taps.play() } label: {
            LabeledContent(name, value: String(repeating: "•", count: taps.rawValue))
        }
        .accessibilityValue(taps.rawValue == 1 ? "1 tap" : "\(taps.rawValue) taps")
    }
}

private struct MyExercises: View {
    @ObservedObject var recorder: MotionRecorder
    @State private var custom = ""
    @State private var feedback = ""
    @State private var forgetting = false

    var body: some View {
        List {
            Group {
                Section {
                    TextField("New exercise", text: $custom)
                    if !custom.isEmpty {
                        Button("Add") {
                            if recorder.addExercise(custom) {
                                custom = ""
                                feedback = "Added. Choose it for a set, and the watch learns the movement."
                            } else {
                                feedback = "Use a new name of up to 36 letters, numbers, spaces or hyphens."
                            }
                        }
                    }
                } footer: { if !feedback.isEmpty { Text(feedback) } }
                if !recorder.memory.examples.isEmpty {
                    Section("Learned from you") {
                        ForEach(recorder.memory.examples.keys.sorted(), id: \.self) { name in
                            let count = recorder.memory.examples[name]?.count ?? 0
                            LabeledContent(name, value: count == 1 ? "1 set" : "\(count) sets")
                        }
                        Button("Forget", role: .destructive) { forgetting = true }
                    }
                }
            }
            .recorderRow()
        }
        .navigationTitle("My exercises")
        .confirmationDialog("Forget what the watch learned? Names and workouts stay.", isPresented: $forgetting, titleVisibility: .visible) {
            Button("Forget", role: .destructive) { recorder.forgetExamples() }
        }
    }
}

/// Recording labelled sets, the people who do it, and the way to the iPhone.
private struct Advanced: View {
    @ObservedObject var recorder: MotionRecorder
    let close: () -> Void
    @ObservedObject private var sync = RecordingSync.shared
    @AppStorage("autoDetect") private var automatic = true
    @AppStorage("heartRate") private var heartRate = false
    @State private var newParticipant: UUID?
    @State private var warning: String?

    var body: some View {
        List {
            Group {
                Section("Data Collection") {
                    Button(automatic ? "Open" : "Back to workouts") {
                        automatic.toggle()
                        close()
                    }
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
                Section("iPhone sync") {
                    Text("\(sync.pendingCount) awaiting delivery")
                    if let error = sync.error { Text(error).font(.caption) }
                    Button("Retry pending") { sync.sendPending(retry: true) }
                    Button("Resend all") { sync.sendPending(resendAll: true) }
                }
            }
            .recorderRow()
        }
        .navigationTitle("Advanced")
        .confirmationDialog("Start a new workout?", isPresented: Binding(
            get: { newParticipant != nil }, set: { if !$0 { newParticipant = nil } }
        ), titleVisibility: .visible, presenting: newParticipant) { person in
            Button("Start new workout") {
                if person != recorder.workout.participant { heartRate = false }
                recorder.newWorkout(for: person)
                close()
            }
        } message: { _ in Text("Set numbers and rest will reset. Saved recordings stay on the watch.") }
        .alert("Heart rate", isPresented: Binding(get: { warning != nil }, set: { _ in warning = nil })) {
            Button("OK") {}
        } message: { Text(warning ?? "") }
    }
}
