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
