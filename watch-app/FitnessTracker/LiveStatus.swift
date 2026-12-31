import Foundation

/// What the watch tells the phone during a workout. Fields added later are optional,
/// because the two apps are not always updated at the same moment.
struct LiveWorkoutStatus: Codable, Identifiable, Equatable {
    enum Phase: String, Codable { case ready, lifting, resting, interrupted, ended }

    struct SetSummary: Codable, Identifiable, Equatable {
        let id: UUID
        let exercise: String
        let reps: Int
        var pounds: Double? = nil
        var eachSide: Bool? = nil
        var needsCheck: Bool? = nil         // the name is the watch's guess

        var title: String { needsCheck == true ? exercise + "?" : exercise }
        var repsText: String { LiveWorkoutStatus.text(reps: reps) + (eachSide == true ? " each side" : "") }
        var weightText: String {
            guard let pounds else { return "Weight not set" }
            return pounds == 0 ? "Bodyweight" : "\(pounds.formatted(.number.precision(.fractionLength(0...2)))) lb"
        }
    }

    /// Without news, the watch still reports this often. After missing two reports it counts as
    /// out of reach, and after ten minutes there is nothing worth showing.
    static let heartbeat = 60.0, stale = 150.0, gone = 600.0

    let workout: UUID
    let phase: Phase
    let exercise: String?
    let reps: Int
    let since: Date?
    let lastSet: SetSummary?
    var completedSets: [SetSummary]? = nil
    var updated: Date

    var id: UUID { workout }
    var sets: [SetSummary] { completedSets ?? lastSet.map { [$0] } ?? [] }
    var repsText: String { Self.text(reps: reps) }

    static func text(reps: Int) -> String { reps == 1 ? "1 rep" : "\(reps.formatted(.number)) reps" }

    func age(at date: Date = Date()) -> TimeInterval { date.timeIntervalSince(updated) }

    enum News {
        case none
        case count      // only the set under way moved on
        case more       // worth keeping for a phone that is out of reach
    }

    /// What this says that the last report did not.
    func news(since last: LiveWorkoutStatus?) -> News {
        guard let last, updated.timeIntervalSince(last.updated) < Self.heartbeat else { return .more }
        var same = self
        same.updated = last.updated
        if same == last { return .none }
        return workout == last.workout && phase == last.phase && sets == last.sets ? .count : .more
    }
}

/// A set fixed on the phone during the workout. It holds only what was changed there,
/// because the same set may have been corrected on the watch in the meantime.
struct LiveCorrection: Equatable {
    let workout: UUID
    let set: UUID
    var exercise: String?       // a new name
    var confirmed: String?      // the guess the person saw and saved
    var reps: Int?
    var pounds: Double?

    var isEmpty: Bool { exercise == nil && confirmed == nil && reps == nil && pounds == nil }

    var isValid: Bool {
        [exercise, confirmed].allSatisfy { $0.map(Exercises.valid) ?? true }
            && reps.map { (0...500).contains($0) } ?? true && pounds.map { (0...3500).contains($0) } ?? true
    }

    /// The name the set should get, or nil to leave it. A guess answered on the watch by now stays answered.
    func name(guessed: Bool) -> String? { exercise ?? (guessed ? confirmed : nil) }
}

extension LiveCorrection {
    init(workout: UUID, old: LiveWorkoutStatus.SetSummary, exercise: String, reps: Int, pounds: Double?) {
        let renamed = exercise != old.exercise
        // No weight entered for a bodyweight exercise says nothing about one that needs weight.
        let empty = old.pounds == 0 && Exercises.bodyweight.contains(old.exercise) && !Exercises.bodyweight.contains(exercise)
        self.init(workout: workout, set: old.id,
                  exercise: renamed ? exercise : nil,
                  confirmed: !renamed && old.needsCheck == true && exercise != "Exercise" ? exercise : nil,
                  reps: reps == old.reps ? nil : reps,
                  // The watch looks up another weight for a new name, so send the one that was on the screen.
                  pounds: pounds == old.pounds && (!renamed || empty) ? nil : pounds)
    }

    init?(message: [String: Any]) {
        guard let workout = (message["liveWorkoutID"] as? String).flatMap(UUID.init),
              let set = (message["liveSetID"] as? String).flatMap(UUID.init) else { return nil }
        self.init(workout: workout, set: set, exercise: message["exercise"] as? String, confirmed: message["confirmed"] as? String,
                  reps: message["reps"] as? Int, pounds: message["pounds"] as? Double)
    }

    var message: [String: Any] {
        var fields: [String: Any] = ["liveWorkoutID": workout.uuidString, "liveSetID": set.uuidString]
        fields["exercise"] = exercise
        fields["confirmed"] = confirmed
        fields["reps"] = reps
        fields["pounds"] = pounds
        return fields
    }
}
