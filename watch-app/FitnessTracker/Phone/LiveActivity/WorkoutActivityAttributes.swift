import ActivityKit
import Foundation

struct WorkoutActivityAttributes: ActivityAttributes {
    static let homeURL = URL(string: "fitnesstracker://workout")!
    let workout: UUID

    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable { case ready, lifting, resting, interrupted }
        let phase: Phase
        let exercise: String?
        let reps: Int
        let since: Date?

        var repsText: String { reps == 1 ? "1 rep" : "\(reps.formatted()) reps" }
        var title: String {
            switch phase {
            case .ready: "Ready to lift"
            case .lifting: exercise ?? "Identifying exercise…"
            case .resting: "Resting"
            case .interrupted: "Motion interrupted"
            }
        }
    }
}
