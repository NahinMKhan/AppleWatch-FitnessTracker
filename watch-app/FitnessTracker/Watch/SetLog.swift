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

    var needsCheck: Bool { !sure && !confirmed }
    var title: String { needsCheck ? exercise + "?" : exercise }

    /// Other likely names, best first.
    var alternatives: [String] {
        Array(detected.guesses.map(\.name).filter { $0 != "Other" && $0 != exercise }.prefix(2))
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
