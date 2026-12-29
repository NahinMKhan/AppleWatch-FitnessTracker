import SwiftUI

struct ReviewView: View {
    @ObservedObject var recorder: MotionRecorder
    let set: Recording
    @State private var teach = false
    @State private var discarding = false
    @State private var editingExercise = false
    @State private var editingLoad = false
    @State private var editingReps = false
    @State private var reps = 10
    @FocusState private var repsFocused: Bool
    @State private var editingRIR = false
    @State private var editingReason = false

    var body: some View {
        ScrollView {
            VStack(spacing: 9) {
                if set.isAuto {
                    Text(set.number == nil ? "No clear match" : "Check exercise")
                        .font(.caption).foregroundStyle(.secondary)
                    Button(set.number == nil ? "Choose exercise" : set.exercise) { editingExercise = true }
                    if set.number != nil {
                        Button(set.load?.display ?? "Add weight") { editingLoad = true }
                    }
                } else {
                    Text(set.exercise).font(.system(.headline, design: .rounded))
                }
                if !set.isAuto, let load = set.load, let number = set.number {
                    Text("Set \(number) · \(load.display)").foregroundStyle(.secondary)
                }
                if set.incompleteMotion {
                    Text("Missing motion samples. Repeat this set for complete data.")
                        .font(.caption).foregroundStyle(.orange)
                } else if set.trigger != "manual" {
                    Text("Recording interrupted").font(.caption)
                }
                if set.load != nil || (set.isAuto && set.number != nil) {
                    Button {
                        reps = recorder.review.reps ?? 10
                        editingReps = true
                    } label: {
                        HStack {
                            Text(recorder.review.reps != nil ? "Edit reps" : "Reps")
                            Spacer()
                            Text(recorder.review.reps.map(String.init) ?? "Choose")
                        }
                        .recorderControl()
                    }
                    .buttonStyle(.plain)
                }
                if !set.isAuto && set.load != nil {
                    Button {
                        editingRIR = true
                    } label: {
                        HStack {
                            Text("Reps left")
                            Spacer()
                            Text(recorder.review.rir ?? "Choose")
                        }.recorderControl()
                    }.buttonStyle(.plain)
                    Button {
                        editingReason = true
                    } label: {
                        Text(recorder.review.reason?.rawValue ?? "Why did you stop?")
                            .frame(maxWidth: .infinity).recorderControl()
                    }.buttonStyle(.plain)
                }

                if set.number != nil && !set.incompleteMotion && set.trigger == "manual" {
                    Toggle("Teach watch", isOn: $teach)
                    if teach {
                        Text("Check name and reps. The watch learns your movement from this set.")
                            .font(.caption)
                    }
                }
                if recorder.saving {
                    ProgressView()
                } else if set.readyToSave {
                    ActionButton(title: "Save", icon: "checkmark") {
                        Task { await recorder.save(teach: teach) }
                    }
                } else {
                    Text(set.isAuto ? "Choose an exercise to save." : "Choose reps, reps left and a reason to save.")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                }
                Button { discarding = true } label: {
                    Text("Discard").recorderControl()
                }
                .buttonStyle(.plain)
                    .padding(.vertical, 10)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 6)
            .disabled(recorder.saving)
        }
        .sheet(isPresented: $editingExercise) {
            CrownChoice(title: "Exercise", options: SetView.exercises + recorder.library.names, current: set.exercise) {
                recorder.relabel($0)
                editingExercise = false
            }
        }
        .sheet(isPresented: $editingRIR) {
            CrownChoice(title: "Reps left", options: ["0","1","2","3","4","5+","Unsure"],
                        current: recorder.review.rir) {
                recorder.review.rir = $0
                editingRIR = false
            }
        }
        .sheet(isPresented: $editingReason) {
            CrownChoice(title: "Stop reason", options: StopReason.allCases.map(\.rawValue),
                        current: recorder.review.reason?.rawValue) {
                recorder.review.reason = StopReason(rawValue: $0)
                editingReason = false
            }
        }
        .sheet(isPresented: $editingLoad) {
            WeightView(initial: set.load ?? recorder.load(for: set.exercise) ?? Load(), startAfter: false) {
                recorder.setAutoLoad($0)
                editingLoad = false
            }
        }
        .sheet(isPresented: $editingReps) {
            VStack {
                Picker("Completed reps", selection: $reps) {
                    ForEach(0...500, id: \.self) { Text(String($0)).tag($0) }
                }
                .pickerStyle(.wheel)
                .focused($repsFocused)
                .onAppear { repsFocused = true }
                ActionButton(title: "Done", icon: "checkmark") {
                    recorder.review.reps = reps
                    editingReps = false
                }
            }
            .padding(.horizontal, 8)
            .recorderPage()
        }
        .confirmationDialog("Discard this recording?", isPresented: $discarding, titleVisibility: .visible) {
            Button("Discard", role: .destructive) {
                do { try recorder.discard() } catch { recorder.message = error.localizedDescription }
            }
        }
    }
}
