// From the repo root, compile with:
// swiftc watch-app/FitnessTracker/Watch/Recording.swift watch-app/Tests/main.swift -o /tmp/test-curls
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
