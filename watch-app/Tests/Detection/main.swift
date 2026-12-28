import Foundation

let url = URL(fileURLWithPath: CommandLine.arguments[1])
let model = try JSONDecoder().decode(RecoFitModel.self, from: Data(contentsOf: url))
precondition(model.labels.contains("Bicep Curl") && model.trees.count == 48)
var idle = Array(repeating: 0.0, count: 13)
idle[8] = -1
let still = (0..<400).map { Sample(uptime: Double($0)/50, values: idle) }
precondition(model.classify(still.suffix(300)) == nil)
precondition(model.classify(still.prefix(299)) == nil)
var draft = Recording(workout: Workout(), exercise: AutoDetector.mode, load: nil, includeHeartRate: false)
draft.autoDetected = true
precondition(!draft.readyToSave)
draft.exercise = "Shoulder Press"
draft.number = 1
draft.suggestedExercise = "Lateral Raise"
draft.samples = still
precondition(draft.readyToSave)
let rows = draft.csv(pulses: []).split(separator: "\n")
precondition(rows[1].hasPrefix("Shoulder Press,") && rows[1].hasSuffix(",auto,Lateral Raise"))
precondition(rows[0].split(separator: ",").count == rows[1].split(separator: ",", omittingEmptySubsequences: false).count)
let restored = try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(draft))
precondition(restored.readyToSave && restored.exercise == "Shoulder Press")
let manual = Recording(workout: Workout(), exercise: "Bicep Curl", load: Load(), includeHeartRate: false)
precondition(!manual.isAuto && !manual.readyToSave)
print("Idle, draft recovery, label correction and collection checks passed")

// Replay an optional watch CSV without looking at its exercise or rep labels.
if CommandLine.arguments.count > 2 {
    var detector = AutoDetector(model: model)
    var counters = RepCounters()
    var taps = 0
    var samples = [Sample]()
    for row in try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8).split(separator: "\n").dropFirst() {
        let columns = row.split(separator: ",", omittingEmptySubsequences: false)
        let sample = Sample(uptime: Double(columns[14])!, values: columns[16...28].map { Double($0)! })
        samples.append(sample)
        let previous = counters[detector.suggestion]
        counters.add(sample)
        let before = detector.suggestion
        detector.update(samples)
        if RepFeedback.shouldTap(previous: previous, current: counters[detector.suggestion],
                                 sameExercise: before == detector.suggestion, heartRate: false) {
            taps += 1
        }
        if samples.count < 350 { precondition(detector.suggestion == nil) }
        if before != detector.suggestion { print(samples.count, detector.suggestion ?? "Unknown") }
    }
    if let count = counters[detector.suggestion] {
        print("Reps", count, "live taps after recognition", taps)
    }
    if CommandLine.arguments.count > 4 {
        precondition(counters[detector.suggestion] == Int(CommandLine.arguments[4]))
    }
    if CommandLine.arguments.count > 3 { precondition(detector.suggestion == CommandLine.arguments[3]) }
}

// Synthetic 1.6 s presses, horizontal oscillations and a single isolated jolt.
func motion(axis: Int, tilt: Double = -1, periodic: Bool = true) -> [Sample] {
    (0..<400).map { i in
        var v = Array(repeating: 0.0, count: 13)
        v[6] = tilt
        v[8] = (1 - tilt * tilt).squareRoot()
        v[axis] = periodic ? 0.35 * sin(Double(i) * .pi / 40) : (i == 150 ? 3 : 0)
        v[4] = 0.4
        return Sample(uptime: Double(i)/50, values: v)
    }
}
precondition(RecoFitModel.verticalPress(motion(axis: 0).suffix(300)))
precondition(!RecoFitModel.verticalPress(motion(axis: 1).suffix(300)))
precondition(!RecoFitModel.verticalPress(motion(axis: 2, tilt: 0).suffix(300)))
precondition(!RecoFitModel.verticalPress(motion(axis: 0, periodic: false).prefix(300)))
print("Vertical press checks passed")

// Similar angular speeds can describe very different movements. Exercise
// the axis check independently of the forest and either Crown orientation.
func elbowMotion(axis: Int, direction: Double, period: Double = 90) -> [Sample] {
    (0..<300).map { i in
        let phase = 2 * Double.pi * Double(i) / period
        let angle = Double.pi / 4 * (1 - cos(phase))
        var v = Array(repeating: 0.0, count: 13)
        v[axis] = 2.7 * sin(phase)
        v[6] = direction * cos(angle)
        v[7] = -direction * sin(angle)
        return Sample(uptime: Double(i)/50, values: v)
    }
}
for sign in [-1.0, 1.0] {
    precondition(RecoFitModel.overheadExtension(elbowMotion(axis: 5, direction: sign)[...]))
    precondition(!RecoFitModel.overheadExtension(elbowMotion(axis: 4, direction: sign)[...]))
    precondition(!RecoFitModel.overheadExtension(elbowMotion(axis: 5, direction: sign, period: 270)[...]))
}
print("Overhead extension checks passed")

let network = model.expanded!
precondition(Set(network.labels) == Set(model.labels + RepCounters.additional))
var library = ExerciseLibrary()
library.names = ["My lift"]
let movement = (0..<750).map { index -> Sample in
    var v = idle
    let phase = Double(index) * .pi / 50
    v[2] = 0.25 * sin(phase)
    v[3] = 2 + 2 * sin(phase)
    return Sample(uptime: Double(index) / 50, values: v)
}
precondition(!library.teach("My lift", samples: still, model: model))
let feature = network.normalize(model.features(movement.prefix(300)))
precondition(library.teach("My lift", samples: movement, model: model))
precondition(library.match(feature) == nil)
precondition(library.teach("My lift", samples: movement, model: model))
library.calibrate("My lift", samples: movement, reps: 7)
let saved = try JSONDecoder().decode(ExerciseLibrary.self, from: JSONEncoder().encode(library))
var personalized = AutoDetector(model: model, library: saved)
var stream = [Sample]()
var all = RepCounters()
all.personal = saved.profiles
for sample in movement {
    stream.append(sample)
    personalized.update(stream)
    all.add(sample)
}
precondition(personalized.suggestion == "My lift")
precondition(saved.match(feature.map { $0 + 3 }) == nil)
precondition((6...8).contains(all["My lift"]!))
for name in RepCounters.additional { precondition(all[name]! > 0 || ["Burpees", "Push Ups"].contains(name)) }
print("Personalization and counter checks passed")

for sign in [1.0, -1.0] {
    var counter = RepCounters()
    var time = 0.0
    func hold(_ x: Double, _ y: Double) {
        var v = idle
        v[6] = sign*x
        v[7] = sign*y
        v[8] = -sqrt(1 - x*x - y*y)
        for _ in 0..<20 {
            time += 0.02
            counter.add(Sample(uptime: time, values: v))
        }
    }
    hold(0.3, 0.5)
    hold(0.90, 0.30)
    hold(0.98, 0.03)
    for _ in 0..<10 {
        hold(0.91, 0.32)
        hold(0.98, 0.03)
    }
    hold(0.90, 0.3)
    hold(0.2, 0.6)
    hold(0.98, 0.03)
    precondition(counter.estimates["Push Ups"] == 10)
}
