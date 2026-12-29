// Replays watch CSVs through the same engine the app uses. From the repo root:
// W=watch-app/FitnessTracker/Watch
// swiftc -O $W/{Recording,MotionNet,SetTracker,PersonalMemory,WorkoutEngine}.swift \
//   watch-app/Tests/Workout/main.swift -o /tmp/workout-test
// /tmp/workout-test $W/MotionNet.bin [set.csv …]
import Foundation

let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
let net = MotionNet(data)!
precondition(MotionNet(data.dropLast(2)) == nil && MotionNet(Data([1, 2])) == nil)

// A right wrist mirrors a left one, and turning the case twice changes nothing.
let probe = Sample(uptime: 0, values: [0.1, 0.2, 0.3, 1, 2, 3, 0.4, 0.5, 0.6, 0, 0, 0, 1])
func mirrored(_ s: Sample) -> Sample {
    var v = s.values
    for i in [0, 6, 4, 5] { v[i] = -v[i] }
    return Sample(uptime: s.uptime, values: v)
}
func turned(_ s: Sample) -> Sample {
    var v = s.values
    for i in [0, 1, 3, 4, 6, 7] { v[i] = -v[i] }
    return Sample(uptime: s.uptime, values: v)
}
let left = WristFrame()
precondition(WristFrame(rightWrist: true).input(mirrored(probe)) == left.input(probe))
precondition(WristFrame(turned: true).input(turned(probe)) == left.input(probe))
precondition(WristFrame(rightWrist: true, turned: true).input(turned(mirrored(probe))) == left.input(probe))

// Nothing should be logged from a still wrist, and memory must stay bounded.
let idle = WorkoutEngine(net: net, frame: left)
for i in 0..<15000 {
    let s = Sample(uptime: Double(i) / 50, values: [0, 0, 0, 0, 0, 0, 0, 0, -1, 0, 0, 0, 1])
    precondition(idle.add(s) == nil)
}
precondition(idle.live == WorkoutEngine.Live() && idle.finish() == nil)
precondition(idle.storedSamples < 1500)

// Tracker: opens on sustained activity, counts spikes once, back-dates, closes when quiet.
func output(_ active: Float, _ rep: Float = 0) -> MotionNet.Output {
    MotionNet.Output(active: active, names: [-0.1, -2.4], rep: rep, features: [1, 2])
}
var tracker = SetTracker()
for _ in 0..<50 { precondition(tracker.add(output(0)) == nil) }
for i in 0..<100 { precondition(tracker.add(output(1, i % 20 == 10 ? 0.9 : 0.05)) == nil) }
precondition(tracker.open?.reps.count == 5 && tracker.open!.confirmed && tracker.open!.start <= 50)
var finished: SetTracker.Open?
for _ in 0..<60 { if let s = tracker.add(output(0)) { finished = s } }
precondition(finished?.reps.count == 5 && tracker.open == nil)
// A steady tempo rejects a bump between beats and keeps a weak repetition on the beat.
let beats: [(Int, Float)] = [(10, 0.9), (22, 0.8), (28, 0.3), (34, 0.9), (46, 0.25), (58, 0.9), (70, 0.9)]
precondition(SetTracker.rhythm(beats.map { SetTracker.Peak(frame: $0.0, height: $0.1) }, .init()) == [10, 22, 34, 46, 58, 70])
// Lower peaks halfway through each repetition are not repetitions.
let halves = (0..<14).map { SetTracker.Peak(frame: 10 + 6 * $0, height: $0 % 2 == 0 ? 0.9 : 0.55) }
precondition(SetTracker.rhythm(halves, .init()) == (0..<7).map { 10 + 12 * $0 })
// Movement without repetitions is not a set.
for _ in 0..<100 { precondition(tracker.add(output(1)) == nil) }
for _ in 0..<60 { precondition(tracker.add(output(0)) == nil) }
print("Engine, wrist frame and tracker checks passed")

// Personal memory: a correction changes the next answer, survives saving, and can be undone.
var memory = PersonalMemory()
let names = ["Bicep Curl", "Lateral Raise"], score = [-0.3, -1.4]
let style = [Float](repeating: 0.5, count: 96), other = [Float](repeating: 9, count: 96)
func top(_ m: PersonalMemory, _ x: [Float]) -> String { m.rank(score: score, features: x, names: names, previous: nil)[0].name }
precondition(top(memory, style) == "Bicep Curl")
memory.learn("Hammer Curl", features: style)
memory.learn("Hammer Curl", features: style.map { $0 + 0.01 })
let restored = try JSONDecoder().decode(PersonalMemory.self, from: JSONEncoder().encode(memory))
precondition(top(restored, style) == "Hammer Curl" && top(restored, other) == "Bicep Curl")
let guesses = restored.rank(score: score, features: style, names: names, previous: "Bicep Curl")
precondition(abs(guesses.reduce(0) { $0 + $1.probability } - 1) < 1e-6)
memory.forget(features: style)
memory.forget(features: style.map { $0 + 0.01 })
precondition(memory == PersonalMemory())
// Examples from other weights are dropped, those from the same weights are kept.
memory = memory.matching(net.id)
memory.learn("Dips", features: style)
precondition(memory.matching(net.id) == memory && memory.matching("new").examples.isEmpty)
memory.forget(features: style)
for i in 0..<20 { memory.learn("Dips", features: [Float(i)]) }
precondition(memory.examples["Dips"]!.count == PersonalMemory.limit)
memory.learn("Dips", features: [.nan])
precondition(memory.examples["Dips"]!.allSatisfy { !$0[0].isNaN })
print("Personal memory checks passed")

func column(_ rows: [[Substring]], _ name: String) -> Int { rows[0].firstIndex { $0 == name }! }
let dump = CommandLine.arguments.contains("--dump")
for path in CommandLine.arguments.dropFirst(2) where path.hasSuffix(".csv") {
    let rows = try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n")
        .map { $0.split(separator: ",", omittingEmptySubsequences: false) }
    let t = column(rows, "uptime_s"), first = column(rows, "ax_g")
    let samples = rows.dropFirst().map { r in Sample(uptime: Double(r[t])!, values: (first..<first + 13).map { Double(r[$0])! }) }
    if dump {
        net.reset()
        for s in samples {
            if let o = net.add(left.input(s)) { print(o.active, o.rep, o.names.map { "\($0)" }.joined(separator: " ")) }
        }
        continue
    }
    let engine = WorkoutEngine(net: net, frame: left)
    var sets = [DetectedSet](), live = [Int]()
    for s in samples {
        if let done = engine.add(s) { sets.append(done) }
        live.append(engine.live.reps)
    }
    if let last = engine.finish() { sets.append(last) }
    let truth = rows[1][column(rows, "completed_reps")]
    print((path as NSString).lastPathComponent, rows[1][0], truth, "->",
          sets.map { "\($0.guesses[0].name) \(Int($0.guesses[0].probability * 100))% x\($0.repTimes.count)" })
}
