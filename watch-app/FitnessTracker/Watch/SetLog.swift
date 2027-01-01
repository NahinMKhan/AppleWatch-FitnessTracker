import Foundation

/// One set as the person sees it. Editable until the workout is saved.
struct LoggedSet: Identifiable, Codable {
    var id = UUID()
    let detected: DetectedSet
    let start, end: Date
    var exercise: String            // the best guess until someone checks it
    var reps: Int
    var load: Load?
    var sure = true                 // false when the watch was guessing
    var confirmed = false           // the person checked or changed the name
    var byHand = false              // added from the menu, so there is no motion
    var repsLeft: String?           // how many more the person thinks they had
    var loadTyped: Bool?            // the weight was set for this very set, not carried over
    var eachSide: Bool?             // one arm at a time; nil follows what is remembered for the exercise
    var before: String?             // the name it had until the last change
    var repsEdited: Bool?           // nil in legacy drafts; true once the user edits reps

    var needsCheck: Bool { !sure && !confirmed }
    var title: String { needsCheck ? exercise + "?" : exercise }

    /// A corrected count has no one-to-one match with the detected peaks.
    private var usesOriginalPeaks: Bool {
        repsEdited != true && (detected.countDelta ?? 0) == 0 && reps == detected.repTimes.count
    }

    /// The count this set may also have had, until someone changes it.
    var otherCount: Int? {
        guard usesOriginalPeaks, let lean = detected.lean, lean != 0 else { return nil }
        return reps + lean
    }

    /// The name before a change, then other likely names, best first. Ones this person has done come up sooner.
    func alternatives(known: [String: Int] = [:]) -> [String] {
        let old = [before].compactMap { $0 }.filter { $0 != exercise && $0 != "Exercise" }
        var likely = Dictionary(uniqueKeysWithValues: detected.guesses.map { ($0.name, $0.probability) })
        for guess in detected.guesses {
            // Once there is a history, a tenth would never beat what this person has done before.
            if let name = Exercises.alike[guess.name], likely[name] == nil { likely[name] = (known.isEmpty ? 0.1 : 0.3) * guess.probability }
        }
        let ranked = likely.filter { $0.key != "Other" && $0.key != exercise && !old.contains($0.key) }
            .map { ($0.key, $0.value * (known[$0.key] == nil ? 1 : 3)) }
        return Array((old + ranked.sorted { ($0.1, $1.0) > ($1.1, $0.0) }.map(\.0)).prefix(2))
    }

    /// How much longer the last two repetitions took than the early ones, when it is clear.
    /// Tired muscles slow down, but so does a pause, so this is a fact and not a verdict.
    var slowdown: Int? {
        let t = detected.repTimes
        guard usesOriginalPeaks, t.count >= 5 else { return nil }
        let gaps = zip(t.dropFirst(), t).map { $0 - $1 }, n = gaps.count
        let early = gaps.prefix(max(2, n / 2)).sorted(), usual = (early[(early.count - 1) / 2] + early[early.count / 2]) / 2
        let last = gaps.suffix(2), slower = (last.reduce(0, +) / 2 / usual - 1) * 100
        guard last.min()! > usual, gaps[n - 1] <= 1.6 * gaps[n - 2], slower >= 25 else { return nil }
        return Int(slower.rounded())
    }

    /// What there is to say about effort, or nil.
    var effort: String? {
        let left = repsLeft.map { $0 == "0" ? "To failure" : "\($0) left" }
        let parts = [left, slowdown.map { "slowed \($0)%" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension LoggedSet {
    init(found: DetectedSet, start: Date, end: Date) {
        let (name, sure) = Self.name(from: found.guesses, doubt: found.doubt ?? false)
        self.init(detected: found, start: start, end: end, exercise: name,
                  reps: found.repTimes.count + (found.countDelta ?? 0), sure: sure)
    }

    init(byHand exercise: String, reps: Int, load: Load?, at date: Date) {
        let nothing = DetectedSet(start: 0, end: 0, repTimes: [], guesses: [], evidence: [], features: [], samples: [])
        self.init(detected: nothing, start: date, end: date, exercise: exercise, reps: reps, load: load,
                  confirmed: true, byHand: true)
    }

    /// "Other" is exercise the network has no name for, so offer the next best name as a guess.
    static func name(from guesses: [Guess], doubt: Bool = false) -> (String, sure: Bool) {
        guard let first = guesses.first else { return ("Exercise", false) }
        if first.name != "Other" { return (first.name, first.probability >= WorkoutEngine.nameThreshold && !doubt) }
        return (guesses.first { $0.name != "Other" }?.name ?? "Exercise", false)
    }
}

/// One set of an earlier workout, kept so the lifter can see what to beat.
struct PastSet: Codable, Equatable {
    let reps: Int
    let pounds: Double?

    func text(unit: Bool = true) -> String {
        guard let pounds, pounds > 0 else { return reps == 1 ? "1 rep" : "\(reps) reps" }
        return "\(reps) × \(pounds.formatted())" + (unit ? " lb" : "")
    }

    /// The same set as it was done last time, or how many sets there were.
    static func lastTime(_ past: [PastSet], set number: Int, unit: Bool = true, lead: String = "Last time") -> String? {
        guard !past.isEmpty else { return nil }
        if number <= past.count { return "\(lead) \(past[number - 1].text(unit: unit))" }
        return past.count == 1 ? "Last time 1 set" : "Last time \(past.count) sets"
    }
}

/// Everything that can happen to a workout's sets, free of UI so tests can cover it.
struct SetLog {
    private(set) var sets: [LoggedSet] = []

    init(_ sets: [LoggedSet] = []) { self.sets = sets.sorted { $0.start < $1.start } }

    subscript(id: UUID) -> LoggedSet? { sets.first { $0.id == id } }

    /// Counts within one exercise, starting at 1.
    func number(of set: LoggedSet) -> Int {
        (sets.filter { $0.exercise == set.exercise }.firstIndex { $0.id == set.id } ?? 0) + 1
    }

    /// Exercises in the order they were first done.
    var exercises: [(name: String, sets: [LoggedSet])] {
        var order: [String] = []
        for set in sets where !order.contains(set.exercise) { order.append(set.exercise) }
        return order.map { name in (name, sets.filter { $0.exercise == name }) }
    }

    var unchecked: Int { sets.filter(\.needsCheck).count }

    /// What to remember for next time. Unanswered guesses are left out.
    var past: [String: [PastSet]] {
        Dictionary(grouping: sets.filter { !$0.needsCheck }, by: \.exercise)
            .mapValues { $0.map { PastSet(reps: $0.reps, pounds: $0.load?.pounds.weight) } }
    }

    /// The last weight of each exercise, to start from next time. Unanswered guesses are left out.
    var loads: [String: Load] {
        sets.reduce(into: [:]) { if !$1.needsCheck, let load = $1.load { $0[$1.exercise] = load } }
    }

    /// The weight used last in this workout, otherwise the one from an earlier workout.
    func load(for exercise: String, earlier: Load?) -> Load? {
        sets.last { $0.exercise == exercise && $0.load != nil }?.load ?? earlier
            ?? (Exercises.bodyweight.contains(exercise) ? Load() : nil)
    }

    mutating func add(_ set: LoggedSet, earlier: Load?) {
        var set = set
        if set.load == nil { set.load = load(for: set.exercise, earlier: earlier) }
        sets.append(set)
    }

    mutating func rename(_ id: UUID, to name: String, earlier: Load?) {
        guard let i = sets.firstIndex(where: { $0.id == id }) else { return }
        if sets[i].exercise != name {
            // The old weight belonged to the wrong exercise, unless it was typed in for this set.
            let old = sets[i].load, typed = sets[i].loadTyped == true ? old : nil
            sets[i].before = sets[i].exercise
            sets[i].exercise = name
            sets[i].load = nil
            // No weight entered for a bodyweight exercise says nothing about one that needs weight.
            let empty = old?.weight == 0 && Exercises.bodyweight.contains(sets[i].before ?? "")
            sets[i].load = typed ?? load(for: name, earlier: earlier) ?? (sets[i].confirmed && !empty && !sets[i].byHand ? old : nil)
        }
        sets[i].confirmed = true
    }

    /// Also fills in other sets of the exercise that have no weight yet.
    mutating func setLoad(_ load: Load, for id: UUID) -> [UUID] {
        guard let name = self[id]?.exercise else { return [] }
        var changed: [UUID] = []
        for i in sets.indices where sets[i].id == id || (sets[i].exercise == name && sets[i].load == nil) {
            sets[i].load = load
            if sets[i].id == id { sets[i].loadTyped = true }
            changed.append(sets[i].id)
        }
        return changed
    }

    mutating func setReps(_ reps: Int, for id: UUID) {
        guard let i = sets.firstIndex(where: { $0.id == id }) else { return }
        sets[i].reps = min(500, max(0, reps))
        sets[i].repsEdited = true
    }

    mutating func setRepsLeft(_ left: String?, for id: UUID) {
        guard let i = sets.firstIndex(where: { $0.id == id }) else { return }
        sets[i].repsLeft = left
    }

    /// One arm at a time or not. Earlier sets of the exercise that followed the remembered
    /// choice keep it, because `usual` is about to change.
    mutating func setEachSide(_ on: Bool, for id: UUID, usual: Bool) -> [UUID] {
        guard let name = self[id]?.exercise else { return [] }
        var changed: [UUID] = []
        for i in sets.indices where sets[i].id == id || (sets[i].exercise == name && sets[i].eachSide == nil) {
            sets[i].eachSide = sets[i].id == id ? on : usual
            changed.append(sets[i].id)
        }
        return changed
    }

    /// The watch noticed the other arm taking its turn after this set. Whoever said no for the exercise is right.
    mutating func noticeOtherArm(after id: UUID) -> Bool {
        guard let i = sets.firstIndex(where: { $0.id == id }), sets[i].eachSide == nil,
              !sets.contains(where: { $0.exercise == sets[i].exercise && $0.eachSide == false }) else { return false }
        sets[i].eachSide = true
        return true
    }

    /// Repetitions and pounds moved. A set done one side at a time counts twice.
    func total(eachSide: Set<String>) -> (reps: Int, pounds: Double) {
        sets.reduce(into: (0, 0)) { sum, set in
            let reps = set.reps * (set.eachSide ?? eachSide.contains(set.exercise) ? 2 : 1)
            sum.0 += reps
            sum.1 += Double(reps) * (set.load?.pounds.weight ?? 0)
        }
    }

    mutating func remove(_ id: UUID) { sets.removeAll { $0.id == id } }

    /// One answer often settles other sets of the same movement. Taking it back opens them again.
    mutating func recheck(memory: PersonalMemory, names: [String], earlier: (String) -> Load?) -> [UUID] {
        var changed: [UUID] = []
        for i in sets.indices where !sets[i].confirmed && sets[i].detected.evidence.count == names.count {
            let d = sets[i].detected, first = LoggedSet.name(from: d.guesses, doubt: d.doubt ?? false)
            guard !first.sure else { continue }         // it never needed an answer
            let guesses = memory.rank(score: d.evidence, features: d.features, names: names, previous: nil, grip: d.grip)
            let doubt = memory.doubts(guesses, score: d.evidence, features: d.features, names: names, previous: nil, grip: d.grip)
            let (name, sure) = LoggedSet.name(from: guesses, doubt: doubt)
            let new = sure ? name : first.0
            guard new != sets[i].exercise || sure != sets[i].sure else { continue }
            if new != sets[i].exercise {
                let typed = sets[i].loadTyped == true ? sets[i].load : nil
                sets[i].exercise = new
                sets[i].load = nil
                sets[i].load = typed ?? load(for: new, earlier: earlier(new))
            }
            sets[i].sure = sure
            changed.append(sets[i].id)
        }
        return changed
    }
}
