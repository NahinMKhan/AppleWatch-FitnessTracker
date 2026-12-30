// From the repo root, compile with:
// swiftc watch-app/FitnessTracker/Watch/{Recording,ExerciseLibrary}.swift watch-app/Tests/main.swift -o /tmp/test-curls
import Foundation

func count(_ segments: [(Double, Int)], sign: Double = 1) -> Int {
    var detector = CurlCounter()
    var time = 0.0
    for (value, ticks) in segments {
        for _ in 0..<ticks {
            if value.isFinite { detector.add(time: time, gravityX: sign * value) }
            time += 0.02
        }
    }
    return detector.reps
}

let down = (0.95, 30)
let top = (-0.60, 25)
let cycle = [down, (0.1, 15), top, (0.2, 15), down]
let ten = Array(repeating: cycle, count: 10).flatMap { $0 }
precondition(count(ten) == 10)
precondition(count(ten, sign: -1) == 10)
precondition(count([down, (0.05, 60), down]) == 0)
precondition(count([down, top]) == 0)
precondition(count([down, top, (.nan, 30), down]) == 0)
precondition(count([down, top, top, top, down, down]) == 1)
precondition(count([down, (-1, 1), down]) == 0)
precondition(count(cycle + [top, (.nan, 30), down]) == 1)
print("Curl counter tests passed")

func simulate(_ segments: [(Double, Double, Int)]) -> RepCounters {
    var time = 0.0
    var counters = RepCounters()
    for (x, acceleration, ticks) in segments {
        for _ in 0..<ticks {
            time += 0.02
            if !x.isFinite { continue }
            var v = Array(repeating: 0.0, count: 13)
            v[6] = x
            v[0] = acceleration
            counters.add(Sample(uptime: time, values: v))
        }
    }
    return counters
}

let upright = (-0.95, 0.0, 30)
let armDown = (0.95, 0.0, 30)
let horizontal = (0.05, 0.0, 30)
let gap = (Double.nan, 0.0, 20)
let drive = (-0.95, 0.35, 25)
let brake = (-0.95, -0.35, 25)
let press = "Shoulder Press"
let lateral = "Lateral Raise"
let triceps = "Overhead Tricep Extensions"
precondition(simulate([armDown, horizontal, armDown])[lateral] == 1)
precondition(simulate([upright, horizontal, upright])[triceps] == 1)
precondition(simulate([armDown, horizontal, gap, armDown])[lateral] == 0)
precondition(simulate([upright, horizontal])[triceps] == 0)
precondition(simulate([upright, drive, brake, upright, drive, brake])[press] == 2)
precondition(simulate([upright, drive, gap, brake])[press] == 0)
precondition(simulate([upright, (-0.95, 1.0, 1), brake])[press] == 0)
precondition(simulate([upright]).estimates.values.allSatisfy { $0 == 0 })
precondition(RepCounters()["Walking"] == nil)
precondition(RepFeedback.shouldTap(previous: 0, current: 1, sameExercise: true, heartRate: false))
precondition(!RepFeedback.shouldTap(previous: nil, current: 4, sameExercise: false, heartRate: false))
precondition(!RepFeedback.shouldTap(previous: 3, current: 5, sameExercise: false, heartRate: false))
precondition(!RepFeedback.shouldTap(previous: 2, current: 2, sameExercise: true, heartRate: false))
precondition(!RepFeedback.shouldTap(previous: 2, current: 3, sameExercise: true, heartRate: true))
print("Additional counters and tap checks passed")

// Briefly crossing upright while putting the arm down isn't a completed extension.
let passingThrough = (-0.95, 0.0, 10)
precondition(simulate([upright, horizontal, passingThrough, horizontal])[triceps] == 0)
precondition(simulate([upright, horizontal, passingThrough, gap, upright])[triceps] == 0)
precondition(simulate([upright, horizontal, upright, horizontal, passingThrough, horizontal])[triceps] == 1)
precondition(simulate([upright, horizontal, upright, horizontal, upright])[triceps] == 2)
print("Extension return checks passed")

// Recovery, corrections and export.
var idle = Array(repeating: 0.0, count: 13)
idle[8] = -1
let still = (0..<400).map { Sample(uptime: Double($0)/50, values: idle) }
var draft = Recording(workout: Workout(), exercise: AutoDetector.mode, load: nil, includeHeartRate: false)
draft.autoDetected = true
precondition(!draft.readyToSave)
draft.exercise = "Shoulder Press"
draft.number = 1
draft.suggestedExercise = "Lateral Raise"
draft.samples = still
precondition(draft.readyToSave)
let rows = draft.csv(pulses: []).split(separator: "\n")
precondition(rows[1].hasPrefix("Shoulder Press,") && rows[1].hasSuffix(",auto,Lateral Raise,,,,"))
precondition(rows[0].split(separator: ",").count == rows[1].split(separator: ",", omittingEmptySubsequences: false).count)
let restored = try JSONDecoder().decode(Recording.self, from: JSONEncoder().encode(draft))
precondition(restored.readyToSave && restored.exercise == "Shoulder Press")
let manual = Recording(workout: Workout(), exercise: "Bicep Curl", load: Load(), includeHeartRate: false)
precondition(!manual.isAuto && !manual.readyToSave)
draft.labelConfirmed = false
precondition(draft.csv(pulses: []).split(separator: "\n")[1].hasSuffix(",auto,Lateral Raise,0,,,"))
draft.nameSure = true
precondition(draft.csv(pulses: []).split(separator: "\n")[1].hasSuffix(",auto,Lateral Raise,0,1,,"))
print("Draft recovery, label correction and export checks passed")

// Custom exercises keep the counter that best fits confirmed counts.
var library = ExerciseLibrary()
library.names = ["My lift"]
let movement = (0..<750).map { index -> Sample in
    var v = idle
    let phase = Double(index) * .pi / 50
    v[2] = 0.25 * sin(phase)
    v[3] = 2 + 2 * sin(phase)
    return Sample(uptime: Double(index) / 50, values: v)
}
library.calibrate("My lift", samples: movement, reps: 7)
let stored = try JSONDecoder().decode(ExerciseLibrary.self, from: JSONEncoder().encode(library))
var all = RepCounters()
all.personal = stored.profiles
for sample in movement { all.add(sample) }
precondition((6...8).contains(all["My lift"]!))
// Profiles saved by earlier versions also held model features. They still load.
let legacy = Data(#"{"names":["My lift"],"examples":{"My lift":[[1,2]]},"errors":{}}"#.utf8)
let migrated = try JSONDecoder().decode(ExerciseLibrary.self, from: legacy)
precondition(migrated.names == ["My lift"])
print("Custom exercise checks passed")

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
print("Push-up checks passed")
