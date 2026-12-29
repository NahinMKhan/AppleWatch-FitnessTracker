// Replays watch CSVs through the same engine the app uses. From the repo root:
// W=watch-app/FitnessTracker/Watch
// swiftc -O $W/{Recording,MotionNet,SetTracker,PersonalMemory,WorkoutEngine,SetLog}.swift \
//   $W/../Exercises.swift watch-app/Tests/Workout/main.swift -o /tmp/workout-test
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
// Missing any one of those lower peaks must not double the count.
for missed in stride(from: 1, to: 13, by: 2) {
    let rest = halves.indices.filter { $0 != missed }.map { halves[$0] }
    precondition(SetTracker.rhythm(rest, .init()) == (0..<7).map { 10 + 12 * $0 })
}
// Equal peaks are all repetitions, even with a pause in the middle.
let paused = (0..<12).map { SetTracker.Peak(frame: 10 + 12 * $0 + ($0 > 5 ? 10 : 0), height: 0.9) }
precondition(SetTracker.rhythm(paused, .init()).count == 12)
// A heavy set of two clear repetitions counts. One, or two vague ones, does not,
// unless the same exercise came just before.
func heavy(_ tracker: inout SetTracker, reps: Int, height: Float) -> Int? {
    var found: Int?
    for i in 0..<(20 * reps + 10) { _ = tracker.add(output(1, i % 20 == 19 && i < 20 * reps ? height : 0.05)) }
    for _ in 0..<60 { if let s = tracker.add(output(0)) { found = s.reps.count } }
    return found
}
var lifter = SetTracker()
precondition(heavy(&lifter, reps: 2, height: 0.6) == nil && heavy(&lifter, reps: 1, height: 0.9) == nil)
precondition(heavy(&lifter, reps: 2, height: 0.9) == 2 && heavy(&lifter, reps: 2, height: 0.6) == 2)
var nameless = SetTracker.Tuning()
nameless.other = 0
var stray = SetTracker(tuning: nameless)
precondition(heavy(&stray, reps: 3, height: 0.9) == nil && heavy(&stray, reps: 5, height: 0.9) == 5)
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

// The set log: guesses, corrections that settle other sets, weights and sets added by hand.
func found(_ names: [(String, Double)], at time: Double, features: [Float] = [0], evidence: [Double] = [], reps: Int = 8) -> LoggedSet {
    let d = DetectedSet(start: time, end: time + 20, repTimes: (0..<reps).map(Double.init),
                        guesses: names.map { Guess(name: $0.0, probability: $0.1) }, evidence: evidence, features: features, samples: [])
    return LoggedSet(found: d, start: Date(timeIntervalSince1970: time), end: Date(timeIntervalSince1970: time + 20))
}
var today = SetLog()
let sure = found([("Squats", 0.95), ("Lunges", 0.05)], at: 0)
precondition(sure.sure && !sure.needsCheck && sure.title == "Squats" && sure.reps == 8)
let unsure = found([("Lat Rows", 0.5), ("Other", 0.3), ("Lat Pulldowns", 0.1), ("Dips", 0.05), ("Squats", 0.05)], at: 100)
precondition(unsure.title == "Lat Rows?" && unsure.alternatives == ["Lat Pulldowns", "Dips"])
let unnamed = found([("Other", 0.9), ("Dips", 0.1)], at: 200)
precondition(unnamed.exercise == "Dips" && unnamed.needsCheck)
precondition(found([], at: 0).exercise == "Exercise")
today.add(sure, earlier: Load(weight: 135)); today.add(unsure, earlier: nil); today.add(unnamed, earlier: nil)
precondition(today[sure.id]!.load == Load(weight: 135) && today[unsure.id]!.load == nil && today[unnamed.id]!.load == Load())
precondition(today.unchecked == 2 && today.exercises.map(\.name) == ["Squats", "Lat Rows", "Dips"])
today.rename(unsure.id, to: "Squats", earlier: Load(weight: 95))
precondition(today.number(of: today[unsure.id]!) == 2 && today[unsure.id]!.load == Load(weight: 135) && today.unchecked == 1)
today.rename(unsure.id, to: "Chest Flies", earlier: nil)
precondition(today[unsure.id]!.load == Load(weight: 135)) // a confirmed set keeps a weight it already had
let second = found([("Chest Flies", 0.9)], at: 300)
today.add(second, earlier: nil)
precondition(today[second.id]!.load == Load(weight: 135))
precondition(today.setLoad(Load(weight: 40), for: second.id) == [second.id] && today[unsure.id]!.load == Load(weight: 135))
today.setReps(-3, for: second.id); precondition(today[second.id]!.reps == 0)
today.remove(second.id); precondition(today[second.id] == nil && today.sets.count == 3)
var hand = SetLog([LoggedSet(byHand: "Leg Press", reps: 12, load: nil, at: .now), LoggedSet(byHand: "Leg Press", reps: 10, load: nil, at: .now)])
precondition(hand.unchecked == 0 && hand.setLoad(Load(weight: 270), for: hand.sets[1].id).count == 2 && hand.sets[0].load?.weight == 270)
// One answer settles a similar set but not a different one.
var pair = SetLog()
let names2 = ["Lat Rows", "Lat Pulldowns"], split = [log2(0.5), log2(0.5)].map { $0 * 0.6 }
let twins = [0, 1].map { found([("Lat Rows", 0.5), ("Lat Pulldowns", 0.5)], at: Double($0) * 100, features: style, evidence: split) }
let far = found([("Lat Rows", 0.5), ("Lat Pulldowns", 0.5)], at: 300, features: other, evidence: split)
(twins + [far]).forEach { pair.add($0, earlier: nil) }
var learned = PersonalMemory()
learned.learn("Lat Pulldowns", features: style)
pair.rename(twins[0].id, to: "Lat Pulldowns", earlier: Load(weight: 100))
precondition(pair.recheck(memory: learned, names: names2) { _ in Load(weight: 90) } == [twins[1].id])
precondition(pair[twins[1].id]!.exercise == "Lat Pulldowns" && pair[twins[1].id]!.load == Load(weight: 100))
precondition(pair.unchecked == 1 && pair[far.id]!.needsCheck)
let saved = try JSONDecoder().decode(LoggedSet.self, from: JSONEncoder().encode(pair.sets[0]))
precondition(saved.exercise == "Lat Pulldowns" && saved.confirmed)
print("Set log checks passed")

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
