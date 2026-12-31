import Foundation

/// One finished set. Raw motion stays in the CSV with the same id.
struct SetEntry: Codable, Identifiable, Equatable {
    var id = UUID()
    var session: String
    var person = ""
    var exercise: String
    var reps: Int?
    var weight: Double?             // 0 is bodyweight, nil is not entered
    var unit = "lb"
    var start: Date
    var end: Date
    var note = ""
    var eachSide: Bool?             // one arm at a time, so the work counts twice
    var checked = true              // false while the name is the watch's guess
    var edited = false
    var reportedRIR: String?
    var stopReason: String?
    var predictedRepsInReserve: Int?

    var reserveEstimate: String? {
        guard !failedAttempt, !reportedZeroRIR,
              let predicted = predictedRepsInReserve, predicted > 0 else { return nil }
        return "Est. \(predicted.formatted(.number)) \(predicted == 1 ? "rep" : "reps") in reserve"
    }

    var failedAttempt: Bool { stopReason == "Failed next rep" }
    var reportedZeroRIR: Bool {
        reportedRIR == "0" || (reportedRIR == nil && note.components(separatedBy: " · ").contains("To failure"))
    }

    var pounds: Double? {
        weight.map { unit == "kg" ? Measurement(value: $0, unit: UnitMass.kilograms).converted(to: .pounds).value : $0 }
    }

    var weightText: String {
        guard let weight else { return "No weight" }
        return weight == 0 ? "Bodyweight" : "\(weight.formatted()) \(unit)"
    }

    var repsText: String {
        guard let reps else { return "No reps" }
        return (reps == 1 ? "1 rep" : "\(reps) reps") + (eachSide == true ? " each side" : "")
    }

    var volume: Double { (pounds ?? 0) * Double(reps ?? 0) * (eachSide == true ? 2 : 1) }
}

extension SetEntry {
    /// Reads the first row of an exported recording. Nil for rest, walking and unfinished files.
    init?(csv head: String) {
        let lines = head.split(separator: "\n")
        guard lines.count > 1 else { return nil }
        var f = [String: String]()
        for (key, value) in zip(lines[0].split(separator: ","), lines[1].split(separator: ",", omittingEmptySubsequences: false)) {
            f[String(key)] = String(value)
        }
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let id = f["set_id"].flatMap(UUID.init), let name = f["label"], !name.isEmpty,
              let number = f["set_number"], !number.isEmpty,
              let start = f["start_utc"].flatMap(format.date(from:)) else { return nil }
        self.init(id: id, session: f["session_id"] ?? "", person: f["participant_id"] ?? "", exercise: name,
                  reps: f["completed_reps"].flatMap(Int.init), weight: f["weight"].flatMap(Double.init),
                  unit: f["unit"].flatMap { $0.isEmpty ? nil : $0 } ?? "lb", start: start,
                  end: f["end_utc"].flatMap(format.date(from:)) ?? start, checked: f["label_confirmed"] != "0" || f["name_sure"] == "1")
        reportedRIR = f["reported_rir"].flatMap { $0.isEmpty ? nil : $0 }
        stopReason = f["stop_reason"].flatMap { $0.isEmpty ? nil : $0 }
        predictedRepsInReserve = f["predicted_reps_in_reserve"].flatMap(Int.init)
        var notes: [String] = []
        if let left = f["reported_rir"], !left.isEmpty {
            notes.append(left == "0" ? "To failure" : left == "1" ? "1 rep left" : left == "Unsure" ? "Reps left unsure" : "\(left) reps left")
        }
        if failedAttempt { notes.append("Failed next rep") }
        if let slower = f["last_reps_slower_percent"], !slower.isEmpty { notes.append("Last reps \(slower)% slower") }
        if let end = f["end_trigger"], !["manual", "auto", ""].contains(end) { notes.append("Interrupted") }
        note = notes.joined(separator: " · ")
        if f["each_side"] == "1" { eachSide = true }
    }

    /// The recording with this entry's corrections, so exports match what the app shows.
    func corrected(csv: String) -> String {
        guard edited else { return csv }
        var lines = csv.split(separator: "\n", omittingEmptySubsequences: false)
        // Older recordings have no place for it.
        if eachSide == true, let first = lines.first, !first.contains(",each_side") {
            lines = lines.enumerated().map { i, line in line.isEmpty ? line : line + (i == 0 ? ",each_side" : ",") }
        }
        guard let header = lines.first?.split(separator: ",") else { return csv }
        let new = ["label": exercise, "completed_reps": reps.map(String.init) ?? "", "weight": weight.map { "\($0)" } ?? "",
                   "unit": weight == nil ? "" : unit, "label_confirmed": checked ? "1" : "0",
                   "each_side": eachSide == true ? "1" : "0"]
        let columns = header.enumerated().compactMap { i, name in new[String(name)].map { (i, $0) } }
        return ([lines[0]] + lines.dropFirst().map { line in
            var cells = line.split(separator: ",", omittingEmptySubsequences: false)
            guard cells.count == header.count else { return line }
            for (i, value) in columns { cells[i] = Substring(value) }
            return Substring(cells.joined(separator: ","))
        }).joined(separator: "\n")
    }
}

/// The sets of one visit to the gym.
struct WorkoutEntry: Identifiable, Equatable {
    let sets: [SetEntry]            // oldest first, never empty
    var id: UUID { sets[0].id }
    var start: Date { sets[0].start }
    var end: Date { sets.map(\.end).max()! }
    var minutes: Int { max(1, Int(end.timeIntervalSince(start) / 60)) }
    var volume: Double { sets.reduce(0) { $0 + $1.volume } }
    /// Guessed names nobody confirmed yet. One answer covers all sets of an exercise.
    var unchecked: Int { Set(sets.filter { !$0.checked }.map(\.exercise)).count }

    var exercises: [(name: String, sets: [SetEntry])] {
        var order: [String] = []
        for set in sets where !order.contains(set.exercise) { order.append(set.exercise) }
        return order.map { name in (name, sets.filter { $0.exercise == name }) }
    }
}

struct WorkoutHighlights {
    enum RecordKind: String, CaseIterable {
        case weight = "Weight PR"
        case volume = "Volume PR"
    }

    struct Record: Identifiable {
        let exercise: String
        let kind: RecordKind
        let pounds: Double
        let setID: UUID?
        var id: String { kind.rawValue + ":" + exercise }

        var valueText: String { "\(pounds.formatted(.number.precision(.fractionLength(0...1)))) lb" }
    }

    let records: [Record]

    /// `me` holds the IDs that are the same person.
    init(workout: WorkoutEntry, history: [WorkoutEntry], me: Set<String> = []) {
        let person = workout.sets[0].person
        let same = me.contains(person) ? me : [person]
        let previous = history.filter { $0.start < workout.start && same.contains($0.sets[0].person) }
        var weights: [String: Double] = [:]
        var volumes: [String: Double] = [:], partial: [String: Double] = [:]
        for earlier in previous {
            for (name, sets) in earlier.exercises {
                if let weight = Self.topWeight(sets)?.pounds {
                    weights[name] = max(weights[name, default: 0], weight)
                }
                if let volume = Self.totalVolume(sets) { volumes[name] = max(volumes[name, default: 0], volume) }
                // With a set unknown it was at least this much, so it can only prevent a record.
                partial[name] = max(partial[name, default: 0], sets.filter(\.checked).reduce(0) { $0 + $1.volume })
            }
        }

        var records: [Record] = []
        for (name, sets) in workout.exercises {
            if let previous = weights[name], let top = Self.topWeight(sets),
               let weight = top.pounds, weight > previous {
                records.append(Record(exercise: name, kind: .weight, pounds: weight, setID: top.id))
            }
            if let previous = volumes[name], let volume = Self.totalVolume(sets), volume > max(previous, partial[name] ?? 0) {
                records.append(Record(exercise: name, kind: .volume, pounds: volume, setID: nil))
            }
        }
        self.records = records
    }

    private static func topWeight(_ sets: [SetEntry]) -> SetEntry? {
        sets.filter { $0.checked && ($0.reps ?? 0) > 0 && ($0.pounds ?? 0) > 0 }.max {
            ($0.pounds ?? 0, $0.reps ?? 0) < ($1.pounds ?? 0, $1.reps ?? 0)
        }
    }

    /// Only a workout whose sets are all known can set a record, in pounds.
    private static func totalVolume(_ sets: [SetEntry]) -> Double? {
        let logged = sets.filter { $0.reps != 0 }
        guard !logged.isEmpty,
              logged.allSatisfy({ $0.checked && ($0.reps ?? 0) > 0 && $0.pounds != nil }) else { return nil }
        let volume = logged.reduce(0) { $0 + $1.volume }
        return volume > 0 ? volume : nil
    }
}

/// How one exercise went in one workout.
struct ProgressPoint: Identifiable, Equatable {
    let date: Date
    let weight: Double?             // heaviest set, in pounds. 0 is bodyweight, nil is not entered
    let reps: Int                   // most repetitions in one set
    let volume: Double
    var id: Date { date }
}

/// Whose workouts these are. The watch makes up an ID for each lifter, and a new one after
/// it was installed again, so one person can have several.
struct Lifters: Codable, Equatable {
    static let phone = "local-phone"        // typed in on this iPhone

    private(set) var mine: Set<String> = []
    private(set) var others: Set<String> = []

    init(mine: Set<String> = []) { self.mine = mine }

    /// Until there is an answer, the first lifter owns this iPhone.
    func me(in history: History) -> Set<String> {
        guard mine.isEmpty, others.isEmpty else { return mine.union([Self.phone]) }
        let first = history.entries.values.filter { $0.person != Self.phone }.min { $0.start < $1.start }
        return Set([Self.phone, first?.person].compactMap { $0 })
    }

    /// The newest lifter nobody was asked about.
    func unknown(in history: History) -> String? {
        let known = me(in: history).union(others)
        return history.entries.values.filter { !known.contains($0.person) }.max { $0.start < $1.start }?.person
    }

    mutating func answer(_ person: String, isMe: Bool, in history: History) {
        choose(isMe ? me(in: history).union([person]) : me(in: history).subtracting([person]),
               among: Set([person]).union(others).union(me(in: history)))
    }

    mutating func choose(_ people: Set<String>, among all: Set<String>) {
        mine = people.subtracting([Self.phone])
        others = all.subtracting(people).subtracting([Self.phone])
    }
}

/// One set typed in on the iPhone.
struct TypedSet: Codable, Identifiable, Equatable {
    enum Effort: String, Codable, CaseIterable {
        case unspecified = "Not logged"
        case zero = "0 reps left"
        case failed = "Failed next rep"
    }

    var id = UUID()
    var exercise = ""
    var reps = 10
    var weight = ""
    var effort = Effort.unspecified
    var copied: String?             // the weight taken over from the set before

    /// Another set like this one.
    func next() -> TypedSet {
        TypedSet(exercise: exercise, reps: reps, weight: weight, copied: weight.isEmpty ? nil : weight)
    }

    /// A weight that was only copied belongs to the exercise it was copied from.
    mutating func choose(_ name: String) {
        if name != exercise, weight == copied { weight = "" }
        exercise = name
    }

    var isEmpty: Bool { exercise.isEmpty && weight.isEmpty }

    var pounds: Double? {
        Double(weight.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "."))
    }

    var valid: Bool {
        Exercises.valid(exercise) && (weight.trimmingCharacters(in: .whitespaces).isEmpty
                                      || pounds.map { (0...3500).contains($0) } == true)
    }
}

/// A workout being typed in. It is stored after every change until it is saved.
struct TypedWorkout: Codable, Equatable {
    var sets = [TypedSet()]
    var opened = Date()
    var changed = Date()            // when a set was last entered
    var chosenStart: Date?
    var chosenMinutes: Int?

    var isEmpty: Bool { sets.allSatisfy(\.isEmpty) }

    /// Typed in between sets, it lasted from the first entry to the last.
    var start: Date { chosenStart ?? chosenMinutes.map { changed.addingTimeInterval(-60 * Double($0)) } ?? opened }
    var minutes: Int {
        if let chosenMinutes { return chosenMinutes }
        let typing = max(1, Int(changed.timeIntervalSince(opened) / 60))
        guard let chosenStart else { return min(600, typing) }
        if chosenStart <= changed, opened.timeIntervalSince(chosenStart) <= 3 * 60 * 60 {
            return min(600, max(1, Int(changed.timeIntervalSince(chosenStart) / 60)))
        }
        // Typed in long afterwards, only the person knows. An hour is a start.
        return typing < 10 ? 60 : min(600, typing)
    }

    /// The clock starts with the first entry, not with an empty form. Finishing it
    /// the next day doesn't make the workout a day long.
    mutating func touch(before old: [TypedSet], at now: Date = Date()) {
        if old.allSatisfy(\.isEmpty) { opened = now; changed = now }
        if now.timeIntervalSince(changed) < 3 * 60 * 60 { changed = now }
    }

    func entries() -> [SetEntry] {
        let session = UUID().uuidString, start = start, step = 60 * Double(minutes) / Double(sets.count)
        return sets.enumerated().map { i, set in
            let stop: String? = set.effort == .failed ? "Failed next rep" : nil
            return SetEntry(id: set.id, session: session, person: Lifters.phone, exercise: set.exercise, reps: set.reps, weight: set.pounds,
                            start: start.addingTimeInterval(Double(i) * step), end: start.addingTimeInterval(Double(i + 1) * step),
                            note: set.effort == .zero ? "To failure" : stop ?? "", edited: true,
                            reportedRIR: set.effort == .zero ? "0" : nil, stopReason: stop)
        }
    }
}

/// Everything the iPhone knows, free of UI and files so tests can cover it.
struct History: Codable, Equatable {
    private(set) var entries: [UUID: SetEntry] = [:]
    private(set) var removed: Set<UUID> = []

    var people: Set<String> { Set(entries.values.map(\.person)) }

    func knows(_ id: UUID) -> Bool { entries[id] != nil || removed.contains(id) }

    /// A recording can arrive twice. The first copy and any corrections win.
    mutating func add(_ entry: SetEntry) {
        if !knows(entry.id) { entries[entry.id] = entry }
    }

    /// `named` is false when the name was not chosen or confirmed, so a guess stays a guess.
    mutating func update(_ entry: SetEntry, named: Bool = true) {
        var entry = entry
        entry.edited = true
        entry.checked = named || entry.checked
        // No weight entered for a bodyweight exercise says nothing about one that needs weight.
        if entry.weight == 0, let old = entries[entry.id], old.weight == 0, Exercises.bodyweight.contains(old.exercise),
           !Exercises.bodyweight.contains(entry.exercise) { entry.weight = nil }
        entries[entry.id] = entry
    }

    /// The other sets of an exercise in the workout this set belongs to.
    func others(like entry: SetEntry) -> [SetEntry] {
        workouts(person: entry.person).first { $0.sets.contains { $0.id == entry.id } }?.sets
            .filter { $0.id != entry.id && $0.exercise == entry.exercise } ?? []
    }

    /// Stores a set changed by hand and returns every set that changed with it. A new weight also goes to
    /// the exercise's sets without one, as on the watch. `all` renames the sets that shared the old name.
    mutating func edit(_ entry: SetEntry, named: Bool, all: Bool = false) -> [UUID] {
        let old = entries[entry.id], same = old.map(others) ?? []
        update(entry, named: named)
        var changed = [entry.id]
        if all, let old, old.exercise != entry.exercise {
            for var set in same {
                set.exercise = entry.exercise
                update(set)
                changed.append(set.id)
            }
        }
        guard let new = entries[entry.id], new.weight != nil, new.weight != old?.weight else { return changed }
        for var set in others(like: new) where set.weight == nil {
            set.weight = new.weight
            set.unit = new.unit
            update(set, named: false)
            if !changed.contains(set.id) { changed.append(set.id) }
        }
        return changed
    }

    /// Whether this is the person's most recent set of its exercise.
    func isLatest(_ entry: SetEntry) -> Bool {
        !entries.values.contains { $0.person == entry.person && $0.exercise == entry.exercise && $0.start > entry.start }
    }

    mutating func remove(_ id: UUID) {
        entries[id] = nil
        removed.insert(id)
    }

    /// Newest first. A gap of three hours starts another workout, because older
    /// versions of the watch app kept one session open for days.
    func workouts(person: String? = nil) -> [WorkoutEntry] {
        var result: [WorkoutEntry] = []
        let mine = entries.values.filter { person == nil || $0.person == person }
        for sets in Dictionary(grouping: mine, by: { $0.person + $0.session }).values {
            var group: [SetEntry] = []
            for set in sets.sorted(by: { ($0.start, $0.id.uuidString) < ($1.start, $1.id.uuidString) }) {
                if let last = group.last, set.start.timeIntervalSince(last.end) > 3 * 60 * 60 {
                    result.append(WorkoutEntry(sets: group))
                    group = []
                }
                group.append(set)
            }
            result.append(WorkoutEntry(sets: group))
        }
        return result.sorted { $0.start > $1.start }
    }

    /// One point per workout, oldest first.
    static func progress(of exercise: String, in workouts: [WorkoutEntry]) -> [ProgressPoint] {
        workouts.reversed().compactMap { workout in
            let sets = workout.sets.filter { $0.exercise == exercise && ($0.reps ?? 0) > 0 }
            guard !sets.isEmpty else { return nil }
            return ProgressPoint(date: workout.start, weight: sets.compactMap(\.pounds).max(),
                                 reps: sets.compactMap(\.reps).max() ?? 0, volume: sets.reduce(0) { $0 + $1.volume })
        }
    }

    /// What changed since the first workout, in pounds. In repetitions only for exercises without weight,
    /// because more repetitions with an unknown weight say little.
    static func change(of exercise: String, _ points: [ProgressPoint]) -> (amount: Double, weighted: Bool)? {
        let known = points.filter { $0.weight != nil }
        if known.contains(where: { $0.weight! > 0 }) {
            return known.count > 1 ? (known.last!.weight! - known.first!.weight!, true) : nil
        }
        let same = Exercises.bodyweight.contains(exercise) ? points : known
        guard same.count > 1 else { return nil }
        return (Double(same.last!.reps - same.first!.reps), false)
    }

    /// The best earlier weight, to mark new records. Nil the first time.
    static func best(of exercise: String, before date: Date, in workouts: [WorkoutEntry]) -> Double? {
        workouts.filter { $0.start < date }.flatMap(\.sets)
            .filter { $0.exercise == exercise && ($0.reps ?? 0) > 0 }.compactMap(\.pounds).max()
    }
}
