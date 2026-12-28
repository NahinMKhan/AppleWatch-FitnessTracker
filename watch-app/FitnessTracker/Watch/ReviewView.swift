import SwiftUI

struct ReviewView: View {
    @ObservedObject var recorder: MotionRecorder
    let set: Recording
    @State private var discarding = false
    @State private var editingExercise = false
    @State private var editingLoad = false
    @State private var editingReps = false
    @State private var reps = 10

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
                            Text(set.exercise == "Bicep Curl" ? "Edit reps" : "Reps")
                            Spacer()
                            Text(recorder.review.reps.map(String.init) ?? "Choose")
                        }
                        .recorderControl()
                    }
                    .buttonStyle(.plain)
                }
                if !set.isAuto && set.load != nil {
                    Text("Reps left").font(.subheadline)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3)) {
                        ForEach(["0", "1", "2", "3", "4", "5+"], id: \.self) { value in
                            choice(value, selected: recorder.review.rir == value) {
                                recorder.review.rir = value
                            }
                        }
                    }
                    choice("Unsure", selected: recorder.review.rir == "unknown") {
                        recorder.review.rir = "unknown"
                    }

                    Text("Why did you stop?").font(.subheadline).padding(.top, 6)
                    ForEach(StopReason.allCases, id: \.self) { reason in
                        choice(reason.rawValue, selected: recorder.review.reason == reason) {
                            recorder.review.reason = reason
                        }
                    }
                }

                if recorder.saving {
                    ProgressView()
                } else if set.readyToSave {
                    ActionButton(title: "Save", icon: "checkmark") {
                        Task { await recorder.save() }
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
            List(SetView.exercises, id: \.self) { label in
                Button(label) { recorder.relabel(label); editingExercise = false }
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

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .recorderControl(selected: selected)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
