// Replays watch CSVs through the same engine the app uses. From the repo root:
// W=watch-app/FitnessTracker/Watch
// swiftc -O $W/{Recording,MotionNet,SetTracker,SetRecount,OtherArm,PersonalMemory,WorkoutEngine,SetLog,MotionWatch,MotionArchive}.swift \
//   $W/../Exercises.swift watch-app/Tests/Workout/main.swift -o /tmp/workout-test
// /tmp/workout-test $W/MotionNet.bin [set.csv or workout.motion …]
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
precondition(idle.storedSamples < 3000)       // a minute

// Tracker: opens on sustained activity, counts spikes once, back-dates, closes when quiet.
func output(_ active: Float, _ rep: Float = 0, lift: Float = 0, other: Float = 0) -> MotionNet.Output {
    MotionNet.Output(active: active, names: [-0.1, -2.4], rep: rep, features: [1, 2], motion: [lift, other, 0, 0, 2 * lift, 0])
}
var tracker = SetTracker()
for _ in 0..<50 { precondition(tracker.add(output(0)) == nil) }
for i in 0..<100 { precondition(tracker.add(output(1, i % 20 == 10 ? 0.9 : 0.05)) == nil) }
precondition(tracker.open?.reps.count == 5 && tracker.open!.confirmed && tracker.open!.start <= 50)
var finished: SetTracker.Open?
for _ in 0..<60 { if let s = tracker.add(output(0)) { finished = s } }
precondition(finished?.reps.count == 5 && tracker.open == nil)
// Getting into position gave a peak on the beat too, but the arm moved another way and the network was not sure yet.
tracker = SetTracker()
finished = nil
for i in 0..<240 {
    let setup = i < 40, wave = i < 200 ? sin(.pi * Float(i) / 10) : 0
    let o = output(setup || i >= 200 ? 0 : 1, i % 20 == 10 && (30..<200).contains(i) ? 0.9 : 0.05,
                   lift: setup ? 0 : wave, other: setup ? wave : 0)
    if let s = tracker.add(o) { finished = s }
    if i == 199 { precondition(tracker.open?.reps.count == 9) }
}
precondition(finished?.reps.count == 8 && finished?.reps.first == 50)
// After a set, the same beat with less movement is the other arm. Rest is not, nor is a set of the same size.
func after(_ size: Float, seconds: Double, active: Float) -> (events: [OtherArm.Event], end: Int, repeats: Bool) {
    var arm = OtherArm(), events = [OtherArm.Event](), end = 0
    let reps = (0..<10).map { 10 + 15 * $0 }, more = Int(seconds / SetTracker.hop)
    func frame(_ i: Int, _ size: Float, _ active: Float) -> MotionNet.Output {
        output(active, size == 1 && i % 15 == 10 ? 0.9 : 0, lift: size * sin(2 * .pi * Float(i) / 15), other: 0.02 * sin(Float(i * i)))
    }
    for i in 0..<150 { _ = arm.add(frame(i, 1, 1)) }
    let shape = arm.shape(reps)
    events += [arm.begin(reps)].compactMap { $0 }
    for i in 150..<(150 + more + 200) {
        if let e = arm.add(i < 150 + more ? frame(i, size, active) : frame(i, 0, 0)) { events.append(e); end = arm.end }
    }
    return (events, end, arm.repeats(shape, (0..<6).map { 160 + 15 * $0 }))
}
let help = after(0.2, seconds: 24, active: 0.4)
precondition(help.events == [.started, .stopped] && abs(help.end - 300) < 50 && help.repeats, "\(help)")
precondition(after(0, seconds: 24, active: 0).events.isEmpty && after(1, seconds: 24, active: 1).events.isEmpty && !after(1, seconds: 24, active: 1).repeats)
// A set can close minutes after its last repetition, when that motion is no longer stored.
do {
    var arm = OtherArm()
    let reps = (0..<10).map { 10 + 15 * $0 }
    for i in 0..<150 { _ = arm.add(output(1, 0, lift: sin(2 * .pi * Float(i) / 15))) }
    let shape = arm.shape(reps)
    for i in 150..<2000 { _ = arm.add(output(0.4, 0, lift: sin(Float(i) / 40))) }
    precondition(arm.begin(reps) == nil && !arm.working && !arm.repeats(shape, reps.map { $0 + 151 }))
}
/// Frames counted as repetitions, for an arm that moves once every `cycle` frames.
func counted(_ peaks: [(frame: Int, height: Float)], cycle: Int? = nil) -> [Int] {
    var track = Track(), rhythm = Rhythm(), rest = peaks[...]
    for t in 0...(peaks.last!.frame + 1) {
        let x = cycle.map { sin(2 * Float.pi * Float(t) / Float($0)) } ?? 0
        track.add([x, 0, 0, 0, 2 * x, 0], keep: 265)
        if let p = rest.first, p.frame == t - 1 { rhythm.add(.init(frame: p.frame, height: p.height), track, .init()); rest.removeFirst() }
    }
    return rhythm.pick(.init()).peaks.map(\.frame)
}
// A steady tempo rejects a bump between beats and keeps a weak repetition on the beat.
precondition(counted([(10, 0.9), (22, 0.8), (28, 0.3), (34, 0.9), (46, 0.25), (58, 0.9), (70, 0.9)]) == [10, 22, 34, 46, 58, 70])
// Lifting and lowering both peak. They move in opposite directions, so they are one repetition.
let both = (0..<14).map { (frame: 40 + 6 * $0, height: Float($0 % 2 == 0 ? 0.9 : 0.8)) }
precondition(counted(both, cycle: 12) == (0..<7).map { 40 + 12 * $0 })
// Missing one of the lower peaks changes nothing, and a higher one costs at most one repetition.
for missed in 1..<13 {
    let count = counted(both.indices.filter { $0 != missed }.map { both[$0] }, cycle: 12).count
    precondition(missed % 2 == 1 ? count == 7 : (6...8).contains(count), "\(missed): \(count)")
}
// The same peaks are all repetitions when each one follows a whole movement.
precondition(counted(both, cycle: 6).count == 14)
// So are equal peaks with a pause in the middle, however long the workout has been.
precondition(counted((0..<12).map { (10 + 12 * $0 + ($0 > 5 ? 10 : 0), 0.9) }).count == 12)
precondition(counted((0..<12).map { (5000 + 12 * $0, 0.9) }, cycle: 12).count == 12)
// After an interruption, the next set starts after the one before it.
var cut = SetTracker(), halves: [(start: Int, end: Int, reps: [Int])] = []
for _ in 0..<2 {
    for i in 0..<131 { _ = cut.add(output(1, i % 20 == 10 ? 0.9 : 0.05)) }     // cut off at the top of the seventh
    let set = cut.interrupt()!
    halves.append((set.start, cut.end, set.reps))
}
precondition(halves[1].start > halves[0].end && halves.allSatisfy { $0.start <= $0.reps[0] && $0.reps.last! <= $0.end && $0.reps.count == 7 })
// A heavy set of two clear repetitions counts. One, or two vague ones, does not,
// unless they took long or the same exercise came just before.
func heavy(_ tracker: inout SetTracker, reps: Int, height: Float, after: Int = 5) -> Int? {
    var found: Int?
    for i in 0..<(20 * reps + after) { _ = tracker.add(output(1, i % 20 == 19 && i < 20 * reps ? height : 0.05)) }
    for _ in 0..<60 { if let s = tracker.add(output(0)) { found = s.reps.count } }
    return found
}
var lifter = SetTracker()
precondition(heavy(&lifter, reps: 2, height: 0.6) == nil && heavy(&lifter, reps: 1, height: 0.9) == nil)
precondition(heavy(&lifter, reps: 2, height: 0.9) == 2 && heavy(&lifter, reps: 2, height: 0.6) == 2)
var slow = SetTracker()
precondition(heavy(&slow, reps: 2, height: 0.6, after: 25) == 2)
var nameless = SetTracker.Tuning()
nameless.other = 0
var stray = SetTracker(tuning: nameless)
precondition(heavy(&stray, reps: 3, height: 0.9) == nil && heavy(&stray, reps: 5, height: 0.9) == 5)
// Movement without repetitions is not a set.
for _ in 0..<100 { precondition(tracker.add(output(1)) == nil) }
for _ in 0..<60 { precondition(tracker.add(output(0)) == nil) }
print("Engine, wrist frame and tracker checks passed")

// Any delivery rate becomes 50 Hz, on-time samples stay as they are, and gaps are reported.
for rate in [10.0, 20, 25, 40, 49.75, 100, 200] {
    var steady = Steady(), count = 0
    for i in 0..<Int(20 * rate) {
        let t = Double(i) / rate, x = Float(sin(t))
        for y in steady.add(t, [x])! {
            count += 1
            precondition(abs(y[0]) <= 1.0001 && (rate != 49.75 || y[0] == x))
        }
    }
    precondition((980...1000).contains(count), "\(rate) Hz gave \(count)")
}
var gaps = Steady()
precondition(gaps.add(0, [1])! == [[1]] && gaps.add(0, [1])! == [] && gaps.add(6, [1]) == nil && gaps.add(6.02, [2])! == [[2]])
precondition((148...150).contains(gaps.add(9.02, [2])!.count))

// Calm seconds with the arm pointing up hint at the other wrist. Sets and movement do not count.
func rest(_ x: Float, seconds: Int, level: Float = 0, shake: Float = 0, _ check: inout WristCheck) {
    for i in 0..<(50 * seconds) { check.add([x + (i % 2 == 0 ? shake : -shake), 0, 0, 0, 0, 0], level: level) }
}
var wrist = WristCheck()
rest(-1, seconds: 30, level: 0.5, &wrist); rest(-1, seconds: 30, shake: 0.5, &wrist); rest(-0.5, seconds: 30, &wrist)
precondition(!wrist.otherWrist)
rest(1, seconds: 60, &wrist); rest(-1, seconds: 29, &wrist); precondition(!wrist.otherWrist)
rest(-1, seconds: 1, &wrist); precondition(wrist.otherWrist)
rest(1, seconds: 1, &wrist); precondition(!wrist.otherWrist)
let swapped = WorkoutEngine(net: net, frame: left)
for i in 0..<1600 { _ = swapped.add(Sample(uptime: Double(i) / 50, values: [0, 0, 0, 0, 0, 0, -1, 0, 0, 0, 0, 0, 1])) }
precondition(swapped.live.otherWrist)
swapped.switchWrist()
for i in 1600..<3200 { _ = swapped.add(Sample(uptime: Double(i) / 50, values: [0, 0, 0, 0, 0, 0, -1, 0, 0, 0, 0, 0, 1])) }
precondition(!swapped.live.otherWrist)

// The motion watchdog restarts a dead stream, waits longer each time and stays calm otherwise.
var guardian = MotionWatch(), actions: [(Double, MotionWatch.Action)] = []
for t in stride(from: 0.0, to: 60, by: 1) {
    let action = guardian.check(now: t, fresh: min(t, 10), paused: false)
    if action != .none { actions.append((t, action)) }
    if t == 13 { precondition(!guardian.blind) }
}
precondition(actions.map(\.0) == [13, 16, 22, 34, 58] && actions.allSatisfy { $0.1 == .restartMotion } && guardian.blind)
precondition(guardian.check(now: 61, fresh: 60.9, paused: false) == .none && !guardian.blind)
precondition(guardian.check(now: 70, fresh: 60, paused: true) == .resumeSession && guardian.check(now: 73, fresh: 60, paused: true) == .restartMotion)
var sleeper = MotionWatch()
sleeper.woke(at: 100)
precondition(sleeper.check(now: 100, fresh: 10, paused: false) == .none && sleeper.check(now: 103, fresh: 10, paused: false) == .restartMotion)

// A stream that repeats one value stays dead however often it is restarted, and a healthy one is left alone.
func simulate(frozenFrom: Double) -> (restarts: Int, blind: Int) {
    var watch = MotionWatch(), pulse = Pulsing(), health = MotionHealth(), fresh = 0.0, restarts = 0, blind = 0
    for i in 0..<(600 * 50) {
        let t = Double(i) / 50
        if pulse.alive(Sample(uptime: t, values: [min(t, frozenFrom)]), &health) { fresh = t }
        guard i % 50 == 0 else { continue }
        if watch.check(now: t, fresh: fresh, paused: false) == .restartMotion { restarts += 1; pulse = Pulsing() }
        if watch.blind { blind += 1 }
    }
    return (restarts, blind)
}
precondition(simulate(frozenFrom: 600) == (0, 0))
let frozen = simulate(frozenFrom: 60)
precondition(frozen.restarts < 30 && frozen.blind > 520, "\(frozen)")

// A whole workout survives its file, and a crash loses only the last block.
let header = MotionArchive.Header(workout: UUID(), person: UUID(), start: Date(timeIntervalSince1970: 5), uptime: 7, rightWrist: true, crownLeft: false, model: "m")
let motion = (0..<1200).map { i in Sample(uptime: 7 + Double(i) * 0.0201, values: (0..<13).map { sin(Double(i) / 9 + Double($0)) }) }
let archiveURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".motion")
let writer = ArchiveWriter(url: archiveURL, header: header)!
motion.forEach(writer.add)
await writer.close()
let stored = try Data(contentsOf: archiveURL)
try FileManager.default.removeItem(at: archiveURL)
let (h, read) = MotionArchive.decode(stored)!
precondition(h.workout == header.workout && h.rightWrist && h.start == header.start && read.count == 1200)
for (a, b) in zip(motion, read) {
    precondition(abs(a.uptime - b.uptime) < 1e-6 && (0..<9).allSatisfy { abs(a.values[$0] - b.values[$0]) < 0.002 })
}
precondition(MotionArchive.decode(stored.dropLast(20))!.1.count == 1000 && MotionArchive.decode(Data([1, 2, 3])) == nil)
print("Delivery rate, wrist, watchdog and archive checks passed")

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
// Answers from before Hammer Curl and Cable Crunches had names may mean those, so they go once.
var before = memory
for name in ["Bicep Curl", "Ab Crunches", "Squats"] { before.learn(name, features: style) }
var earlier = try JSONSerialization.jsonObject(with: JSONEncoder().encode(before)) as! [String: Any]
precondition(earlier.removeValue(forKey: "knows") != nil && before.matching(net.id) == before)
let updated = try JSONDecoder().decode(PersonalMemory.self, from: JSONSerialization.data(withJSONObject: earlier)).matching(net.id)
precondition(Set(updated.examples.keys) == ["Dips", "Squats"] && updated.matching(net.id) == updated)
// A name fixed on the phone replaces the old answer, although the features differ a little, and only that one.
var phone = PersonalMemory()
phone.learn("Bicep Curl", features: style); phone.learn("Bicep Curl", features: style.map { $0 + 0.4 })
phone.correct("Hammer Curl", features: style.map { $0 + 0.07 })
precondition(phone.examples["Bicep Curl"]! == [style.map { $0 + 0.4 }] && phone.examples["Hammer Curl"]!.count == 1)
print("Personal memory checks passed")

// The turn of the forearm tells curls and pushdowns apart, however the watch is worn.
func posture(_ turn: Double, up: Double = 0.3, before: Double = 0.9) -> [Sample] {     // 3 s before, then 10 s of set
    (0..<82).map { i in
        let x = i < 20 ? before : -up, side = (1 - x * x).squareRoot(), a = turn * .pi / 180
        return Sample(uptime: Double(i) * 0.16, values: [0, 0, 0, 0, 0, 0, x, side * sin(a), side * cos(a), 0, 0, 0, 1])
    }
}
func held(_ s: [Sample], _ frame: WristFrame = left) -> Grip? { Grip(s.map(frame.gravity), reps: [32, 44, 56, 68, 80]) }
for turn in [-60.0, 10, 95, 150] {
    let s = posture(turn), grip = held(s)!
    precondition(abs(grip.turn - turn) < 0.01 && !grip.raised && held(posture(turn, before: -0.2))!.raised)
    precondition(held(s.map(mirrored), WristFrame(rightWrist: true)) == grip && held(s.map(turned), WristFrame(turned: true)) == grip)
    precondition(held(s.map(mirrored).map(turned), WristFrame(rightWrist: true, turned: true)) == grip)
}
// An arm that hangs, points up or keeps turning has no grip to speak of, nor does a single repetition.
precondition(held(posture(90, up: -0.5)) == nil && held(posture(90, up: 0.9)) == nil)
precondition(held((0..<82).map { posture(Double($0) * 45)[$0] }) == nil)
precondition(Grip(posture(90).map(left.gravity), reps: [32]) == nil && Grip(posture(90).map(left.gravity), reps: [32, 99]) == nil)
let grips = ["Bicep Curl", "Tricep Pushdowns", "Skull Crushers", "Lat Pulldowns"]
func first(_ turn: Double?, _ p: [Double], raised: Bool = false, _ m: PersonalMemory = PersonalMemory(), _ x: [Float] = other) -> (name: String, asks: Bool) {
    let score = p.map { log($0) }, grip = turn.map { Grip(turn: $0, raised: raised) }
    let g = m.rank(score: score, features: x, names: grips, previous: nil, grip: grip)
    precondition(abs(g.reduce(0) { $0 + $1.probability } - 1) < 1e-6)
    return (g[0].name, m.doubts(g, score: score, features: x, names: grips, previous: nil, grip: grip))
}
let curling = [0.97, 0.01, 0.01, 0.01]
precondition(first(nil, curling) == ("Bicep Curl", false) && first(20, curling) == ("Bicep Curl", false))
precondition(first(95, curling) == ("Hammer Curl", true) && first(160, curling) == ("Reverse Curl", true))    // asked about once
precondition(first(20, curling, raised: true) == ("Bicep Curl", false))                       // a preacher bench
precondition(first(145, [0.75, 0.2, 0.01, 0.04], raised: true).name == "Tricep Pushdowns")     // the hand starts up at the cable
let lying = [0.2, 0.02, 0.7, 0.08]             // an angled bar, a straight one, and a thumb that points up
precondition(first(-60, lying).name == "Skull Crushers" && first(5, lying).name == "Skull Crushers" && first(95, lying).name == "Hammer Curl")
precondition(first(45, curling) == ("Bicep Curl", false))      // half-turned dumbbells
precondition(first(10, [0.01, 0.01, 0.01, 0.97]).name == "Lat Pulldowns")                     // no say about the rest
// One answer is enough, and whoever calls it a bicep curl is believed.
var hammer = PersonalMemory(), plain = PersonalMemory()
hammer.learn("Hammer Curl", features: style); plain.learn("Bicep Curl", features: style)
precondition(first(95, curling, hammer, style) == ("Hammer Curl", false) && first(95, curling, plain, style) == ("Bicep Curl", false))
// Both learned and close together, but the grip leaves no doubt.
plain.learn("Hammer Curl", features: style.map { $0 + 0.02 })
precondition(first(10, curling, plain, style) == ("Bicep Curl", false) && first(60, curling, plain, style).asks)
print("Grip checks passed")

// The set log: guesses, corrections that settle other sets, weights and sets added by hand.
func found(_ names: [(String, Double)], at time: Double, features: [Float] = [0], evidence: [Double] = [], reps: Int = 8) -> LoggedSet {
    let d = DetectedSet(start: time, end: time + 20, repTimes: (0..<reps).map(Double.init),
                        guesses: names.map { Guess(name: $0.0, probability: $0.1) }, evidence: evidence, features: features, samples: [])
    return LoggedSet(found: d, start: Date(timeIntervalSince1970: time), end: Date(timeIntervalSince1970: time + 20))
}
// Names the network can't say are offered beside the one it says instead, unless others are likelier.
let crunch = found([("Lat Pulldowns", 0.7), ("Lat Rows", 0.06), ("Chest Press", 0.05)], at: 0)
precondition(crunch.alternatives() == ["Cable Crunches", "Lat Rows"] && crunch.alternatives(known: ["Lat Rows": 1, "Chest Press": 1]) == ["Cable Crunches", "Lat Rows"])
precondition(found([("Lat Pulldowns", 0.5), ("Lat Rows", 0.2), ("Chest Press", 0.15)], at: 0).alternatives(known: ["Lat Rows": 1, "Chest Press": 1]) == ["Lat Rows", "Chest Press"])
precondition(found([("Bicep Curl", 0.4), ("Lat Rows", 0.3), ("Dips", 0.2)], at: 0).alternatives() == ["Lat Rows", "Dips"])
precondition(Exercises.alike.allSatisfy { Exercises.all.contains($0.key) && Exercises.all.contains($0.value) })
// Sets saved before the grip was kept can still be read.
let gripped = DetectedSet(start: 0, end: 1, repTimes: [], guesses: [], evidence: [], features: [], samples: [], grip: Grip(turn: 90, raised: true))
var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(gripped)) as! [String: Any]
let kept = try JSONDecoder().decode(DetectedSet.self, from: JSONSerialization.data(withJSONObject: fields))
precondition(kept.grip == gripped.grip && fields.removeValue(forKey: "grip") != nil)
let older = try JSONDecoder().decode(DetectedSet.self, from: JSONSerialization.data(withJSONObject: fields))
precondition(older.grip == nil)
var today = SetLog()
let sure = found([("Squats", 0.95), ("Lunges", 0.05)], at: 0)
precondition(sure.sure && !sure.needsCheck && sure.title == "Squats" && sure.reps == 8)
let unsure = found([("Lat Rows", 0.5), ("Other", 0.3), ("Lat Pulldowns", 0.1), ("Dips", 0.05), ("Squats", 0.05)], at: 100)
precondition(unsure.title == "Lat Rows?" && unsure.alternatives() == ["Lat Pulldowns", "Dips"])
precondition(unsure.alternatives(known: ["Squats": 2]) == ["Squats", "Lat Pulldowns"])
// Whatever a wrong tap replaced comes first, so one more tap takes it back.
var slip = SetLog([unsure])
slip.rename(unsure.id, to: "Pull Ups", earlier: nil); slip.rename(unsure.id, to: "Lat Pulldowns", earlier: nil)
precondition(slip.sets[0].alternatives() == ["Pull Ups", "Lat Rows"])
slip.rename(unsure.id, to: "Pull Ups", earlier: nil)
precondition(slip.sets[0].alternatives() == ["Lat Pulldowns", "Lat Rows"])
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
precondition(today.loads == ["Squats": Load(weight: 135), "Chest Flies": Load(weight: 135)]) // the open "Dips?" is left out
let second = found([("Chest Flies", 0.9)], at: 300)
today.add(second, earlier: nil)
precondition(today[second.id]!.load == Load(weight: 135))
precondition(today.setLoad(Load(weight: 40), for: second.id) == [second.id] && today[unsure.id]!.load == Load(weight: 135))
today.setReps(-3, for: second.id); precondition(today[second.id]!.reps == 0)
today.remove(second.id); precondition(today[second.id] == nil && today.sets.count == 3)
var hand = SetLog([LoggedSet(byHand: "Leg Press", reps: 12, load: nil, at: .now), LoggedSet(byHand: "Leg Press", reps: 10, load: nil, at: .now)])
precondition(hand.unchecked == 0 && hand.setLoad(Load(weight: 270), for: hand.sets[1].id).count == 2 && hand.sets[0].load?.weight == 270)
// Leg curls don't take over the weight of the leg press, unless it was typed for that very set.
hand.rename(hand.sets[0].id, to: "Leg Curls", earlier: nil); precondition(hand.sets[0].load == nil)
hand.rename(hand.sets[1].id, to: "Leg Curls", earlier: Load(weight: 90)); precondition(hand.sets[1].load == Load(weight: 270))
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
// A crunch without weight that turns out to be a cable crunch has no weight yet.
var cable = SetLog([found([("Ab Crunches", 0.95)], at: 0)])
cable.rename(cable.sets[0].id, to: "Ab Crunches", earlier: nil)
var bare = SetLog()
bare.add(cable.sets[0], earlier: nil)
precondition(bare.sets[0].load == Load())
bare.rename(bare.sets[0].id, to: "Cable Crunches", earlier: nil)
precondition(bare.sets[0].load == nil && bare.loads.isEmpty)
// A good score is not enough when the name is new to this person and another is possible.
func doubted(_ m: PersonalMemory, _ x: [Float], _ p: [Double], after previous: String? = nil) -> Bool {
    let names = ["Push Ups", "Dips"], score = p.map { log($0) }
    return m.doubts(m.rank(score: score, features: x, names: names, previous: previous), score: score, features: x, names: names, previous: previous)
}
var habits = PersonalMemory()
precondition(doubted(habits, style, [0.9, 0.1]) && !doubted(habits, style, [0.98, 0.02]))
// Once confirmed it is trusted, but a set that matches poorly may be something they never did before.
habits.learn("Push Ups", features: style)
precondition(!doubted(habits, style, [0.9, 0.1]) && doubted(habits, style.map { $0 + 0.7 }, [0.9, 0.1]) && !doubted(habits, style.map { $0 + 0.7 }, [0.98, 0.02]))
// Two exercises that feel the same on this wrist are asked about on a change, not on every set.
habits.learn("Dips", features: style.map { $0 + 0.03 })
precondition(doubted(habits, style, [0.9, 0.1]) && !doubted(habits, style, [0.9, 0.1], after: "Push Ups"))
var asked = found([("Push Ups", 0.93), ("Dips", 0.05)], at: 0).detected
asked.doubt = true
precondition(LoggedSet(found: asked, start: .now, end: .now).needsCheck && !found([("Push Ups", 0.93)], at: 0).needsCheck)
// A close call about the first or last repetition shows the other count until someone changes it.
asked.lean = -1
var close = SetLog([LoggedSet(found: asked, start: .now, end: .now)])
precondition(close.sets[0].otherCount == 7)
close.setReps(7, for: close.sets[0].id)
precondition(close.sets[0].otherCount == nil)
close.setReps(asked.repTimes.count, for: close.sets[0].id)
precondition(close.sets[0].otherCount == nil)
// Slower last repetitions are reported only when clear, and never for a count someone changed.
func paced(_ gaps: [Double]) -> LoggedSet {
    let times = gaps.reduce(into: [0.0]) { $0.append($0.last! + $1) }
    return LoggedSet(found: DetectedSet(start: 0, end: 60, repTimes: times, guesses: [], evidence: [], features: [], samples: []),
                     start: .now, end: .now)
}
precondition(paced([3, 3, 3, 3.2, 4, 4.4]).slowdown == 40 && paced([3, 3, 3, 3, 3, 3.2]).slowdown == nil)
precondition(paced([3, 3, 3, 3, 3, 9]).slowdown == nil && paced([3, 5, 5]).slowdown == nil && paced([3, 3, 3, 3, 5, 2.9]).slowdown == nil)
var tired = SetLog([paced([3, 3, 3, 3.2, 4, 4.4])])
tired.setRepsLeft("1", for: tired.sets[0].id)
precondition(tired.sets[0].effort == "1 left · slowed 40%")
tired.setReps(8, for: tired.sets[0].id)
precondition(tired.sets[0].effort == "1 left")
// V3B countDelta: legacy JSON stays readable, and manual edits never resurrect suppressed badges.
do {
    let legacySet = try JSONDecoder().decode(LoggedSet.self, from: JSONEncoder().encode(tired.sets[0]))
    var rawObj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacySet)) as! [String: Any]
    rawObj.removeValue(forKey: "repsEdited")
    let decodedLegacy = try JSONDecoder().decode(LoggedSet.self, from: JSONSerialization.data(withJSONObject: rawObj))
    precondition(decodedLegacy.repsEdited == nil && decodedLegacy.detected.countDelta == nil)
    for delta in [1, -1] {
        let times = [0.0, 3, 6, 9, 12.2, 16.2, 20.6, 25.0]
        let d = DetectedSet(start: 0, end: 60, repTimes: times, guesses: [], evidence: [], features: [], samples: [], lean: -delta, countDelta: delta)
        var v3log = SetLog([LoggedSet(found: d, start: .now, end: .now)])
        let id = v3log.sets[0].id
        precondition(v3log.sets[0].reps == times.count + delta)
        precondition(v3log.sets[0].otherCount == nil && v3log.sets[0].slowdown == nil)
        v3log.setReps(times.count, for: id)
        precondition(v3log.sets[0].reps == times.count && v3log.sets[0].repsEdited == true)
        precondition(v3log.sets[0].otherCount == nil && v3log.sets[0].slowdown == nil)
    }
}
_ = tired.setLoad(Load(weight: 10), for: tired.sets[0].id)
precondition(tired.total(eachSide: []) == (8, 80) && tired.total(eachSide: ["Exercise"]) == (16, 160))
// One arm at a time is kept per set, so changing the habit leaves earlier sets alone.
var arms = SetLog()
let raises = [0, 1, 2].map { found([("Lateral Raise", 0.95)], at: Double($0) * 100) }
raises.prefix(2).forEach { arms.add($0, earlier: Load(weight: 10)) }
precondition(arms.setEachSide(true, for: raises[1].id, usual: false).count == 2 && arms.total(eachSide: ["Lateral Raise"]) == (24, 240))
arms.add(raises[2], earlier: nil)
precondition(arms.total(eachSide: ["Lateral Raise"]).reps == 40)
precondition(!arms.noticeOtherArm(after: raises[2].id))         // the first set was said to be both arms
_ = arms.setEachSide(true, for: raises[0].id, usual: true)
arms.remove(raises[2].id); arms.add(raises[2], earlier: nil)
precondition(arms.noticeOtherArm(after: raises[2].id) && !arms.noticeOtherArm(after: raises[2].id) && arms[raises[2].id]!.eachSide == true)
precondition(Exercises.oneArm("Dumbbell Rows") && Exercises.oneArm("Cable Thing") && !Exercises.oneArm("Squats") && !Exercises.otherArm("Other"))
// Taking an answer back also takes back what followed from it.
var undo = SetLog()
let three = [0, 1, 2].map { found([("Lat Rows", 0.5), ("Lat Pulldowns", 0.5)], at: Double($0) * 100, features: style, evidence: split) }
three.forEach { undo.add($0, earlier: nil) }
undo.rename(three[0].id, to: "Lat Pulldowns", earlier: Load(weight: 100))
precondition(undo.recheck(memory: learned, names: names2) { _ in nil }.count == 2 && undo.unchecked == 0)
var relearned = PersonalMemory()
relearned.learn("Lat Rows", features: style)
undo.rename(three[0].id, to: "Lat Rows", earlier: nil)
precondition(undo.recheck(memory: relearned, names: names2) { _ in nil }.count == 2)
precondition(undo.sets.allSatisfy { $0.exercise == "Lat Rows" } && undo.unchecked == 0)
_ = undo.recheck(memory: PersonalMemory(), names: names2) { _ in nil }
precondition(undo.unchecked == 2)               // nothing learned is left, so both are open again
// A weight typed under a guess stays with the set when the name changes.
var typed = SetLog()
let guess = found([("Skull Crushers", 0.5), ("Bicep Curl", 0.2)], at: 0)
typed.add(guess, earlier: nil)
_ = typed.setLoad(Load(weight: 32.5), for: guess.id)
typed.rename(guess.id, to: "Bicep Curl", earlier: Load(weight: 25))
precondition(typed.sets[0].load == Load(weight: 32.5))
// What to beat next time. Guesses nobody answered are left out.
typed.add(found([("Bicep Curl", 0.9)], at: 100, reps: 9), earlier: nil)
typed.add(found([("Dips", 0.4)], at: 200), earlier: nil)
let past = typed.past
precondition(past.keys.sorted() == ["Bicep Curl"] && past["Bicep Curl"]! == [PastSet(reps: 8, pounds: 32.5), PastSet(reps: 9, pounds: 32.5)])
precondition(PastSet.lastTime(past["Bicep Curl"]!, set: 2) == "Last time 9 × 32.5 lb" && PastSet.lastTime([], set: 1) == nil)
precondition(PastSet.lastTime(past["Bicep Curl"]!, set: 2, lead: "Next:") == "Next: 9 × 32.5 lb")
precondition(PastSet.lastTime(past["Bicep Curl"]!, set: 3) == "Last time 2 sets" && PastSet(reps: 12, pounds: 0).text() == "12 reps")
print("Set log checks passed")

func column(_ rows: [[Substring]], _ name: String) -> Int { rows[0].firstIndex { $0 == name }! }
let dump = CommandLine.arguments.contains("--dump")
func replay(_ samples: [Sample], _ frame: WristFrame) -> [DetectedSet] {
    let engine = WorkoutEngine(net: net, frame: frame)
    return samples.compactMap(engine.add) + [engine.finish()].compactMap { $0 }
}
for path in CommandLine.arguments.dropFirst(2) where path.hasSuffix(".motion") {
    let (header, samples) = MotionArchive.decode(try Data(contentsOf: URL(fileURLWithPath: path)))!
    print((path as NSString).lastPathComponent, header.start, samples.count, "samples")
    for set in replay(samples, WristFrame(rightWrist: header.rightWrist, turned: header.crownLeft)) {
        let logged = set.repTimes.count + (set.countDelta ?? 0)
        let delta = set.countDelta ?? 0
        let note = delta != 0 ? " (peaks: \(set.repTimes.count), delta: \(delta > 0 ? "+" : "")\(delta))" : ""
        print(" ", header.start.addingTimeInterval(set.start - header.uptime), set.guesses[0].name, "\(Int(set.guesses[0].probability * 100))%", "x\(logged)\(note)")
    }
}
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
    let sets = replay(samples, left)
    let truth = rows[1][column(rows, "completed_reps")]
    print((path as NSString).lastPathComponent, rows[1][0], truth, "->",
          sets.map {
              let logged = $0.repTimes.count + ($0.countDelta ?? 0)
              let d = $0.countDelta ?? 0
              let note = d != 0 ? " (peaks: \($0.repTimes.count), delta: \(d > 0 ? "+" : "")\(d))" : ""
              return "\($0.guesses[0].name) \(Int($0.guesses[0].probability * 100))% x\(logged)\(note)"
          })
}
