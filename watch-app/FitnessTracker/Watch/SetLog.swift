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

    var needsCheck: Bool { !sure && !confirmed }
    var title: String { needsCheck ? exercise + "?" : exercise }

    /// Other likely names, best first. Ones this person has done before come up sooner.
    func alternatives(known: [String: Int] = [:]) -> [String] {
        let others = detected.guesses.filter { $0.name != "Other" && $0.name != exercise }
        let ranked = others.map { ($0.name, $0.probability * (known[$0.name] == nil ? 1 : 3)) }
        return ranked.sorted { ($0.1, $1.0) > ($1.1, $0.0) }.prefix(2).map(\.0)
    }

    /// How much longer the last two repetitions took than the early ones, when it is clear.
    /// Tired muscles slow down, but so does a pause, so this is a fact and not a verdict.
    var slowdown: Int? {
        let t = detected.repTimes
        guard reps == t.count, t.count >= 5 else { return nil }
        let gaps = zip(t.dropFirst(), t).map { $0 - $1 }, n = gaps.count
        let early = gaps.prefix(max(2, n / 2)).sorted(), usual = (early[(early.count - 1) / 2] + early[early.count / 2]) / 2
        let last = gaps.suffix(2), slower = (last.reduce(0, +) / 2 / usual - 1) * 100
        guard last.min()! > usual, gaps[n - 1] <= 1.6 * gaps[n - 2], slower >= 25 else { return nil }
        return Int(slower.rounded())
    }

    /// What there is to say about effort, or nil.
    var effort: String? {
        let left = repsLeft.map { $0 == "0" ? "To failure" : $0 == "1" ? "1 rep left" : "\($0) reps left" }
        let parts = [left, slowdown.map { "Last reps \($0)% slower" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension LoggedSet {
    init(found: DetectedSet, start: Date, end: Date) {
        let (name, sure) = Self.name(from: found.guesses)
        self.init(detected: found, start: start, end: end, exercise: name, reps: found.repTimes.count, sure: sure)
    }

    init(byHand exercise: String, reps: Int, load: Load?, at date: Date) {
        let nothing = DetectedSet(start: 0, end: 0, repTimes: [], guesses: [], evidence: [], features: [], samples: [])
        self.init(detected: nothing, start: date, end: date, exercise: exercise, reps: reps, load: load,
                  confirmed: true, byHand: true)
    }

    /// "Other" is exercise the network has no name for, so offer the next best name as a guess.
    static func name(from guesses: [Guess]) -> (String, sure: Bool) {
        guard let first = guesses.first else { return ("Exercise", false) }
        // The forearm does the same in both, so even a small doubt is worth a question.
        if guesses.count > 1, Set(guesses.prefix(2).map(\.name)) == ["Push Ups", "Dips"], guesses[1].probability >= 0.05 {
            return (first.name, false)
        }
        if first.name != "Other" { return (first.name, first.probability >= WorkoutEngine.nameThreshold) }
        return (guesses.first { $0.name != "Other" }?.name ?? "Exercise", false)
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
            // The old weight belonged to the wrong exercise, unless it was typed in.
            let typed = sets[i].confirmed ? sets[i].load : nil
            sets[i].exercise = name
            sets[i].load = nil
            sets[i].load = load(for: name, earlier: earlier) ?? typed
        }
        sets[i].confirmed = true
    }

    /// Also fills in other sets of the exercise that have no weight yet.
    mutating func setLoad(_ load: Load, for id: UUID) -> [UUID] {
        guard let name = self[id]?.exercise else { return [] }
        var changed: [UUID] = []
        for i in sets.indices where sets[i].id == id || (sets[i].exercise == name && sets[i].load == nil) {
            sets[i].load = load
            changed.append(sets[i].id)
        }
        return changed
    }

    mutating func setReps(_ reps: Int, for id: UUID) {
        guard let i = sets.firstIndex(where: { $0.id == id }) else { return }
        sets[i].reps = min(500, max(0, reps))
    }

    mutating func setRepsLeft(_ left: String, for id: UUID) {
        guard let i = sets.firstIndex(where: { $0.id == id }) else { return }
        sets[i].repsLeft = left
    }

    /// Repetitions and pounds moved. A set done one side at a time counts twice.
    func total(eachSide: Set<String>) -> (reps: Int, pounds: Double) {
        sets.reduce(into: (0, 0)) { sum, set in
            let reps = set.reps * (eachSide.contains(set.exercise) ? 2 : 1)
            sum.0 += reps
            sum.1 += Double(reps) * (set.load?.pounds.weight ?? 0)
        }
    }

    mutating func remove(_ id: UUID) { sets.removeAll { $0.id == id } }

    /// One answer often settles other sets of the same movement.
    mutating func recheck(memory: PersonalMemory, names: [String], earlier: (String) -> Load?) -> [UUID] {
        var changed: [UUID] = []
        for i in sets.indices where sets[i].needsCheck && sets[i].detected.evidence.count == names.count {
            let d = sets[i].detected
            let (name, sure) = LoggedSet.name(from: memory.rank(score: d.evidence, features: d.features,
                                                                names: names, previous: nil))
            guard sure else { continue }
            if name != sets[i].exercise {
                sets[i].exercise = name
                sets[i].load = nil
                sets[i].load = load(for: name, earlier: earlier(name))
            }
            sets[i].sure = true
            changed.append(sets[i].id)
        }
        return changed
    }
}
