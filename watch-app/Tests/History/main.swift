// iPhone history, corrections and exports. From the repo root:
// A=watch-app/FitnessTracker
// swiftc $A/{Exercises,LiveStatus,Phone/History,Watch/Recording}.swift watch-app/Tests/History/main.swift -o /tmp/history-test
import Foundation

let day = 86_400.0, base = Date(timeIntervalSince1970: 1_790_000_000)
func recording(_ exercise: String, _ weight: Double?, _ reps: Int, at date: Date, workout: Workout,
               confirmed: Bool = true, byHand: Bool = false) -> Recording {
    var r = Recording(workout: workout, exercise: exercise, load: Load(weight: weight ?? 0), includeHeartRate: false, start: date, uptime: 0)
    if weight == nil { r.load = nil }
    r.end = date.addingTimeInterval(30)
    r.autoDetected = true
    r.addedByHand = byHand
    r.labelConfirmed = confirmed
    r.trigger = "auto"
    r.review.reps = reps
    if !byHand { r.samples = (0..<3).map { Sample(uptime: Double($0) / 50, values: (0..<13).map(Double.init)) } }
    return r
}

// A recording written by the watch is read back exactly.
let monday = Workout()
let curl = recording("Bicep Curl", 30, 10, at: base, workout: monday)
let entry = SetEntry(csv: curl.csv(pulses: []))!
precondition(entry.id == curl.id && entry.exercise == "Bicep Curl" && entry.reps == 10 && entry.weight == 30 && entry.checked)
precondition(abs(entry.start.timeIntervalSince(base)) < 0.01 && entry.end.timeIntervalSince(entry.start) == 30)
precondition(SetEntry(csv: recording("Lat Rows", nil, 8, at: base, workout: monday, confirmed: false).csv(pulses: []))!.weight == nil)
precondition(!SetEntry(csv: recording("Lat Rows", nil, 8, at: base, workout: monday, confirmed: false).csv(pulses: []))!.checked)
// A name the watch was sure of needs no check on the phone, though nobody confirmed it.
var certain = recording("Lat Rows", 90, 8, at: base, workout: monday, confirmed: false)
certain.nameSure = true
precondition(SetEntry(csv: certain.csv(pulses: []))!.checked)
// Sets added by hand have no motion but still arrive with their details.
let leg = recording("Leg Press", 270, 12, at: base.addingTimeInterval(600), workout: monday, byHand: true)
precondition(SetEntry(csv: leg.csv(pulses: []))!.volume == 270 * 12)
precondition(leg.csv(pulses: []).contains(",manual,"))
// One side at a time counts double, and effort becomes a note.
var single = recording("Lateral Raise", 20, 10, at: base, workout: monday)
single.eachSide = true; single.review.rir = "2"; single.slowdown = 29
let sided = SetEntry(csv: single.csv(pulses: []))!
precondition(sided.volume == 400 && sided.repsText == "10 reps each side" && sided.note == "2 reps left · Last reps 29% slower")
precondition(entry.volume == 300 && entry.repsText == "10 reps" && entry.note.isEmpty)

// Compare like lifts for the same person, and keep failed attempts separate from reported RIR.
let summaryStart = base.addingTimeInterval(day)
var failedCurl = recording("Bicep Curl", 35, 8, at: summaryStart, workout: monday)
failedCurl.review.rir = "0"
failedCurl.review.reason = .failed
let failedEntry = SetEntry(csv: failedCurl.csv(pulses: []))!
var zeroCurl = recording("Bicep Curl", 35, 7, at: summaryStart.addingTimeInterval(90), workout: monday)
zeroCurl.review.rir = "0"
let zeroEntry = SetEntry(csv: zeroCurl.csv(pulses: []))!
var otherPerson = entry
otherPerson.person = "someone else"
otherPerson.weight = 90
var unconfirmed = entry
unconfirmed.checked = false
unconfirmed.weight = 100
let recap = WorkoutHighlights(workout: WorkoutEntry(sets: [failedEntry, zeroEntry]),
                              history: [WorkoutEntry(sets: [entry]), WorkoutEntry(sets: [unconfirmed]),
                                        WorkoutEntry(sets: [otherPerson])])
precondition(recap.records.first(where: { $0.kind == .weight })?.setID == failedEntry.id)
precondition(recap.records.first(where: { $0.kind == .volume })?.pounds == 525)
precondition(WorkoutHighlights(workout: WorkoutEntry(sets: [failedEntry, zeroEntry]),
                               history: [WorkoutEntry(sets: [entry, entry])]).records.map(\.kind) == [.weight])
precondition(WorkoutHighlights(workout: WorkoutEntry(sets: [failedEntry]), history: []).records.isEmpty)
let tiedWeight = recording("Bicep Curl", 30, 12, at: summaryStart, workout: monday)
let volumeOnly = WorkoutHighlights(workout: WorkoutEntry(sets: [SetEntry(csv: tiedWeight.csv(pulses: []))!]),
                                   history: [WorkoutEntry(sets: [entry])])
precondition(volumeOnly.records.map(\.kind) == [.volume])
precondition(volumeOnly.records.first?.pounds == 360)
var estimated = entry
estimated.predictedRepsInReserve = 2
precondition(estimated.reserveEstimate == "Est. 2 reps in reserve")
estimated.predictedRepsInReserve = 1
precondition(estimated.reserveEstimate == "Est. 1 rep in reserve")
estimated.predictedRepsInReserve = 0
precondition(estimated.reserveEstimate == nil)
var conflict = failedEntry
conflict.predictedRepsInReserve = 2
precondition(conflict.reserveEstimate == nil && conflict.note == "To failure · Failed next rep")
conflict = zeroEntry
conflict.predictedRepsInReserve = 1
precondition(conflict.reserveEstimate == nil && conflict.note == "To failure")
// Turned on for a recording from before the column existed, it still reaches the export.
let bench = recording("Bench Press", 100, 5, at: base, workout: monday).csv(pulses: []).split(separator: "\n", omittingEmptySubsequences: false)
let oldFile = bench.map { line in line.isEmpty ? "" : line.split(separator: ",", omittingEmptySubsequences: false).dropLast(2).joined(separator: ",") }.joined(separator: "\n")
var oldEntry = SetEntry(csv: oldFile)!
oldEntry.eachSide = true; oldEntry.edited = true
precondition(SetEntry(csv: oldEntry.corrected(csv: oldFile))!.volume == 1000 && SetEntry(csv: oldFile)!.volume == 500)
// Rest and walking are not sets.
var walk = Recording(workout: monday, exercise: "Walking", load: nil, includeHeartRate: false)
walk.samples = curl.samples
precondition(SetEntry(csv: walk.csv(pulses: [])) == nil && SetEntry(csv: "label\n") == nil && SetEntry(csv: "") == nil)

// Motion survives the trip through a file.
let back = Recording.samples(csv: curl.csv(pulses: []))
precondition(back.count == 3 && back[2].values == curl.samples[2].values && Recording.samples(csv: "x,y\n1,2").isEmpty)

// A correction changes the details on every row and nothing else.
var fixed = entry
fixed.exercise = "Skull Crushers"; fixed.reps = 9; fixed.weight = 32.5; fixed.edited = true
let raw = curl.csv(pulses: []), corrected = fixed.corrected(csv: raw)
precondition(entry.corrected(csv: raw) == raw)
let again = SetEntry(csv: corrected)!
precondition(again.exercise == "Skull Crushers" && again.reps == 9 && again.weight == 32.5 && again.id == entry.id)
precondition(corrected.split(separator: "\n").count == raw.split(separator: "\n").count)
precondition(Recording.samples(csv: corrected).map(\.values) == curl.samples.map(\.values))
precondition(corrected.split(separator: "\n").dropFirst().allSatisfy { $0.hasPrefix("Skull Crushers,") })
print("Recording and export checks passed")

// History: duplicates, corrections and removals.
var history = History()
history.add(entry)
history.update(fixed)
history.add(entry)
precondition(history.entries[entry.id]!.exercise == "Skull Crushers" && history.entries[entry.id]!.edited)
// A crunch without weight that turns out to be a cable crunch has no weight yet.
var crunch = entry
crunch.exercise = "Ab Crunches"; crunch.weight = 0
history.update(crunch)
crunch.exercise = "Sit Ups"
history.update(crunch)
precondition(history.entries[entry.id]!.weight == 0)
crunch.exercise = "Cable Crunches"
history.update(crunch)
precondition(history.entries[entry.id]!.weight == nil)
history.remove(entry.id)
history.add(entry)
precondition(history.entries.isEmpty && history.knows(entry.id))
let copy = try JSONDecoder().decode(History.self, from: JSONEncoder().encode(history))
precondition(copy == history)

// Workouts: same session, split after a long gap, newest first, one person at a time.
func set(_ name: String, _ pounds: Double, _ reps: Int, _ time: Double, session: String, person: String = "a") -> SetEntry {
    SetEntry(session: session, person: person, exercise: name, reps: reps, weight: pounds,
             start: base.addingTimeInterval(time), end: base.addingTimeInterval(time + 30))
}
var log = History()
for s in [set("Squats", 135, 8, 0, session: "1"), set("Squats", 155, 5, 300, session: "1"), set("Lunges", 0, 12, 600, session: "1"),
          set("Squats", 165, 5, 2 * day, session: "1"), set("Squats", 145, 5, 9 * day, session: "2"),
          set("Squats", 400, 5, 9 * day, session: "2", person: "b")] { log.add(s) }
let mine = log.workouts(person: "a")
precondition(mine.map(\.sets.count) == [1, 1, 3] && log.workouts().count == 4 && log.people == ["a", "b"])
precondition(mine[2].exercises.map(\.name) == ["Squats", "Lunges"] && mine[2].minutes == 10)
precondition(mine[2].volume == 135 * 8 + 155 * 5)
let squats = mine.flatMap(\.sets).filter { $0.exercise == "Squats" }.sorted { $0.start < $1.start }
precondition(squats.map(log.isLatest) == [false, false, false, true])
let progress = History.progress(of: "Squats", in: mine)
precondition(progress.map(\.weight) == [155, 165, 145] && progress[0].reps == 8)
precondition(History.best(of: "Squats", before: mine[0].start, in: mine) == 165)
precondition(History.best(of: "Squats", before: mine[2].start, in: mine) == nil)
precondition(History.progress(of: "Dips", in: mine).isEmpty)
let kilos = SetEntry(session: "", exercise: "Squats", reps: 1, weight: 100, unit: "kg", start: base, end: base)
precondition(abs(kilos.pounds! - 220.46) < 0.01)
precondition(Exercises.valid("Hammer Curl 2") && !Exercises.valid("a,b") && !Exercises.valid("1st") && !Exercises.valid(""))
precondition(Set(Exercises.all).count == Exercises.all.count && Exercises.all.allSatisfy(Exercises.valid))
precondition(Exercises.bodyweight.isSubset(of: Exercises.all))
print("History, workout and progress checks passed")

// One edit can settle the whole exercise, but only a chosen name counts as confirmed.
var edits = History()
let curls = (0..<4).map { i in
    SetEntry(session: "e", person: "a", exercise: "Bicep Curl", reps: 10, start: base.addingTimeInterval(Double(i) * 100),
             end: base.addingTimeInterval(Double(i) * 100 + 30), checked: false)
}
curls.forEach { edits.add($0) }
edits.add(SetEntry(session: "later", person: "a", exercise: "Bicep Curl", reps: 10, start: base.addingTimeInterval(day), end: base.addingTimeInterval(day)))
var heavy = curls[0]; heavy.weight = 45
precondition(Set(edits.edit(heavy, named: false)) == Set(curls.map(\.id)))
precondition(curls.allSatisfy { edits.entries[$0.id]!.weight == 45 && !edits.entries[$0.id]!.checked })
precondition(edits.entries.values.filter { $0.weight == nil }.count == 1)              // the other workout
precondition(edits.workouts().last!.unchecked == 1)                                     // one name, not four sets
var heavier = edits.entries[curls[3].id]!; heavier.weight = 50
precondition(edits.edit(heavier, named: false) == [heavier.id] && edits.entries[curls[1].id]!.weight == 45)
var hammer = edits.entries[curls[1].id]!; hammer.exercise = "Hammer Curl"
var alone = edits
precondition(alone.edit(hammer, named: true) == [hammer.id] && alone.others(like: hammer).isEmpty)
precondition(edits.edit(hammer, named: true, all: true).count == 4 && edits.others(like: hammer).count == 3)
precondition(curls.allSatisfy { edits.entries[$0.id]!.exercise == "Hammer Curl" && edits.entries[$0.id]!.checked })
var extra = curls[3]; extra.id = UUID(); extra.exercise = "Hammer Curl"; extra.weight = 50; extra.checked = true
precondition(edits.edit(extra, named: false) == [extra.id] && edits.entries[extra.id]!.checked)

// A weight entered for the first time is no gain.
func point(_ pounds: Double?, _ reps: Int) -> ProgressPoint { ProgressPoint(date: base, weight: pounds, reps: reps, volume: 0) }
precondition(History.change(of: "Squats", [point(nil, 8), point(135, 8)]) == nil)
precondition(History.change(of: "Squats", [point(nil, 8), point(135, 8), point(nil, 5), point(155, 6)])! == (20, true))
precondition(History.change(of: "Squats", [point(nil, 8), point(nil, 9)]) == nil && History.change(of: "Dips", [point(nil, 8), point(0, 9)])! == (1, false))
// Bodyweight is known, so going back to it shows, and so do more lunges without weight.
precondition(History.change(of: "Dips", [point(25, 8), point(0, 12)])! == (-25, true) && History.change(of: "Lunges", [point(0, 10), point(0, 20)])! == (10, false))
precondition(Exercises.partner(of: "Hammer Curl") == "Bicep Curl" && Exercises.partner(of: "Bicep Curl") == "Hammer Curl" && Exercises.partner(of: "Squats") == nil)

// "Add set" copies the weight, but not to another exercise. A typed one stays.
var nextSet = TypedSet(exercise: "Bench Press", reps: 8, weight: "135").next()
precondition(nextSet.weight == "135" && nextSet.reps == 8)
nextSet.choose("Bench Press"); precondition(nextSet.weight == "135")
nextSet.choose("Lateral Raise"); precondition(nextSet.weight.isEmpty && nextSet.exercise == "Lateral Raise")
var own = TypedSet(exercise: "Bench Press", weight: "135").next(); own.weight = "15"; own.choose("Lateral Raise")
precondition(own.weight == "15")
print("Editing checks passed")

// A workout with a set missing its weight can prevent a volume record but not be beaten, and an ID can change hands.
func week(_ n: Double, _ pounds: [Double?], person: String = "a") -> WorkoutEntry {
    WorkoutEntry(sets: pounds.enumerated().map { i, weight in
        var s = set("Squats", weight ?? 0, 10, n * 7 * day + Double(i) * 120, session: "w\(n)", person: person)
        if weight == nil { s.weight = nil }
        return s
    })
}
let light = week(0, [100])
precondition(WorkoutHighlights(workout: week(2, [150, 200]), history: [light, week(1, [200, 200, nil])]).records.isEmpty)
precondition(WorkoutHighlights(workout: week(2, [200, 200, 200]), history: [week(1, [200, 200, nil])]).records.isEmpty)
precondition(WorkoutHighlights(workout: week(2, [200, 200, 200]), history: [light, week(1, [200, 200, nil])]).records.map(\.kind) == [.volume])
precondition(WorkoutHighlights(workout: week(1, [150], person: "b"), history: [week(0, [200])], me: ["a", "b"]).records.isEmpty)
precondition(WorkoutHighlights(workout: week(1, [150], person: "b"), history: [week(0, [200]), week(0, [100], person: "b")], me: ["a"]).records.count == 2)

// Who is who: the first lifter, until the watch comes back with a new ID and someone answers.
var gym = History(), lifters = Lifters()
precondition(lifters.me(in: gym) == [Lifters.phone] && lifters.unknown(in: gym) == nil)
gym.add(set("Squats", 1, 1, -day, session: "p", person: Lifters.phone))
gym.add(set("Squats", 1, 1, 0, session: "1", person: "old"))
precondition(lifters.me(in: gym) == [Lifters.phone, "old"] && lifters.unknown(in: gym) == nil)
gym.add(set("Squats", 1, 1, day, session: "2", person: "new"))
gym.add(set("Squats", 1, 1, 2 * day, session: "3", person: "friend"))
precondition(lifters.unknown(in: gym) == "friend")
lifters.answer("friend", isMe: false, in: gym)
precondition(lifters.unknown(in: gym) == "new" && lifters.me(in: gym) == [Lifters.phone, "old"])
lifters.answer("new", isMe: true, in: gym)
precondition(lifters.unknown(in: gym) == nil && lifters.me(in: gym) == [Lifters.phone, "old", "new"] && lifters.others == ["friend"])
lifters.choose([Lifters.phone, "friend"], among: gym.people)
precondition(lifters.me(in: gym) == [Lifters.phone, "friend"] && lifters.others == ["old", "new"] && lifters.unknown(in: gym) == nil)
// Nobody is a possible answer, and the next lifter is still asked about.
lifters.choose([Lifters.phone], among: gym.people)
gym.add(set("Squats", 1, 1, 3 * day, session: "4", person: "third"))
precondition(lifters.me(in: gym) == [Lifters.phone] && lifters.unknown(in: gym) == "third")
let sameLifters = try JSONDecoder().decode(Lifters.self, from: JSONEncoder().encode(lifters))
precondition(sameLifters == lifters)

// A workout typed in on the phone.
var typed = TypedWorkout(opened: base, changed: base)
precondition(typed.isEmpty && typed.minutes == 1 && !typed.sets[0].valid)
// The clock starts with the first entry, not with the empty form.
let empty = typed.sets
typed.opened = base.addingTimeInterval(-4 * 60 * 60); typed.changed = typed.opened
typed.sets = [TypedSet(exercise: "Leg Press", reps: 12, weight: "270,5", effort: .zero), TypedSet(exercise: "Dips", effort: .failed), TypedSet(exercise: "Dips")]
typed.touch(before: empty, at: base)
precondition(typed.start == base && typed.minutes == 1)
typed.touch(before: typed.sets, at: base.addingTimeInterval(45 * 60))
precondition(typed.minutes == 45 && typed.start == base && typed.sets.allSatisfy(\.valid) && !typed.isEmpty)
typed.touch(before: typed.sets, at: base.addingTimeInterval(day))
precondition(typed.minutes == 45)
let logged = typed.entries()
precondition(logged.allSatisfy { $0.person == Lifters.phone })
precondition(logged.map(\.weight) == [270.5, nil, nil] && logged.map(\.note) == ["To failure", "Failed next rep", ""])
precondition(WorkoutEntry(sets: logged).minutes == 45 && Set(logged.map(\.session)).count == 1 && logged[0].reserveEstimate == nil)
typed.chosenMinutes = 60
precondition(typed.start == base.addingTimeInterval(-15 * 60) && WorkoutEntry(sets: typed.entries()).minutes == 60)
typed.chosenStart = base.addingTimeInterval(-day)
precondition(typed.start == base.addingTimeInterval(-day) && typed.minutes == 60)
// Only the start chosen: ten minutes earlier makes it longer, yesterday says nothing about the length.
var late = TypedWorkout(sets: typed.sets, opened: base, changed: base.addingTimeInterval(45 * 60))
late.chosenStart = base.addingTimeInterval(-10 * 60)
precondition(late.minutes == 55)
late.chosenStart = base.addingTimeInterval(-day)
precondition(late.minutes == 45)
late.changed = base.addingTimeInterval(3 * 60)
precondition(late.minutes == 60)
late.chosenStart = base.addingTimeInterval(-20 * 60)
late.changed = base.addingTimeInterval(200 * 60)
precondition(late.minutes == 220)
late.chosenStart = base; late.changed = base
precondition(late.minutes == 1)
let sameTyped = try JSONDecoder().decode(TypedWorkout.self, from: JSONEncoder().encode(typed))
precondition(sameTyped == typed)
// The watch doesn't know it, so a correction of the watch's own last set still counts.
var both = History()
let onWatch = set("Dips", 20, 8, -5 * day, session: "w")
([onWatch] + logged).forEach { both.add($0) }
precondition(both.isLatest(onWatch) && both.isLatest(logged[2]) && !both.isLatest(logged[1]))
print("Records, lifter and typed workout checks passed")

// The live link: the phone sends only what was changed there.
typealias Summary = LiveWorkoutStatus.SetSummary
let running = UUID(), sure = Summary(id: UUID(), exercise: "Bicep Curl", reps: 10, pounds: 30)
func fix(_ old: Summary, _ name: String? = nil, _ reps: Int? = nil, _ pounds: Double? = nil, blank: Bool = false) -> LiveCorrection {
    let made = LiveCorrection(workout: running, old: old, exercise: name ?? old.exercise, reps: reps ?? old.reps, pounds: blank ? nil : pounds ?? old.pounds)
    precondition(LiveCorrection(message: made.message) == made && made.isValid)
    return made
}
precondition(fix(sure).isEmpty && fix(sure, blank: true).isEmpty)
let weightOnly = fix(sure, nil, nil, 35)
precondition(weightOnly.pounds == 35 && weightOnly.reps == nil && weightOnly.name(guessed: false) == nil && weightOnly.name(guessed: true) == nil)
// With a new name the watch looks up the weight, unless one was typed, even the same one.
let renamed = fix(sure, "Hammer Curl", blank: true)
precondition(renamed.name(guessed: false) == "Hammer Curl" && renamed.pounds == nil && renamed.reps == nil)
precondition(fix(sure, "Hammer Curl", nil, 30).pounds == 30 && fix(sure, "Hammer Curl", nil, 25).pounds == 25)
// Saving a guess confirms it, unless the watch has the answer by now. "Exercise" is no name.
let guess = Summary(id: UUID(), exercise: "Lat Rows", reps: 8, pounds: nil, needsCheck: true)
precondition(guess.title == "Lat Rows?" && sure.title == "Bicep Curl" && !fix(guess).isEmpty)
precondition(fix(guess).name(guessed: true) == "Lat Rows" && fix(guess).name(guessed: false) == nil)
precondition(fix(guess, "Dumbbell Rows").name(guessed: false) == "Dumbbell Rows" && fix(guess, "Dumbbell Rows").confirmed == nil)
precondition(fix(Summary(id: UUID(), exercise: "Exercise", reps: 8, needsCheck: true)).isEmpty)
precondition(LiveCorrection(message: ["liveWorkoutID": "x"]) == nil)
precondition(!LiveCorrection(workout: running, set: sure.id, exercise: "a,b").isValid && !LiveCorrection(workout: running, set: sure.id, reps: 501).isValid)
// An older phone app always sends the name and the reps.
let older = LiveCorrection(message: ["liveWorkoutID": running.uuidString, "liveSetID": sure.id.uuidString, "exercise": "Dips", "reps": 9])!
precondition(older.name(guessed: false) == "Dips" && older.reps == 9 && older.pounds == nil)

// The watch reports what is new, and once a minute that nothing is.
func status(_ phase: LiveWorkoutStatus.Phase, _ reps: Int, _ sets: [Summary], at time: Double) -> LiveWorkoutStatus {
    LiveWorkoutStatus(workout: running, phase: phase, exercise: nil, reps: reps, since: base, lastSet: sets.last,
                      completedSets: sets, updated: base.addingTimeInterval(time))
}
let first = status(.lifting, 3, [], at: 0)
precondition(first.news(since: nil) == .more && status(.lifting, 3, [], at: 59).news(since: first) == .none)
precondition(status(.lifting, 3, [], at: 60).news(since: first) == .more && status(.lifting, 4, [], at: 2).news(since: first) == .count)
precondition(status(.resting, 3, [], at: 2).news(since: first) == .more && status(.lifting, 3, [sure], at: 2).news(since: first) == .more)
precondition(status(.resting, 0, [Summary(id: sure.id, exercise: "Bicep Curl", reps: 11, pounds: 30)], at: 2).news(since: status(.resting, 0, [sure], at: 1)) == .more)
precondition(LiveWorkoutStatus.stale > 2 * LiveWorkoutStatus.heartbeat && LiveWorkoutStatus.gone > LiveWorkoutStatus.stale)
precondition(status(.lifting, 1, [], at: 0).repsText == "1 rep" && Summary(id: UUID(), exercise: "Dips", reps: 1, eachSide: true).repsText == "1 rep each side")
// A report from an older watch app has none of the newer fields.
let plain = Data(#"{"id":"\#(sure.id.uuidString)","exercise":"Dips","reps":5}"#.utf8)
let fromOlder = try JSONDecoder().decode(Summary.self, from: plain)
precondition(fromOlder == Summary(id: sure.id, exercise: "Dips", reps: 5))
// A screen left open keeps the sets when the watch has saved the workout or started another one.
let during = LiveWorkoutStatus(workout: UUID(), phase: .resting, exercise: nil, reps: 0, since: nil, lastSet: sure, completedSets: [sure], updated: base)
var over = during; over.phase = .ended
let saved = LiveWorkoutStatus(workout: during.workout, phase: .ended, exercise: nil, reps: 0, since: nil, lastSet: nil, completedSets: [], updated: base)
let next = LiveWorkoutStatus(workout: UUID(), phase: .ready, exercise: nil, reps: 0, since: nil, lastSet: nil, completedSets: [], updated: base)
precondition(during.following(nil) == during && during.following(over) == over && over.following(during) == during)
precondition(during.following(saved) == over && during.following(next) == over && saved.following(during) == during)

print("Live link checks passed")
