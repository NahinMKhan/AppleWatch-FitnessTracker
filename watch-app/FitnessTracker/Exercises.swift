import Foundation

/// Every exercise that can be picked by name, on the watch and the iPhone.
enum Exercises {
    static let all = recognized + byHand

    /// The watch can name these from motion, or learn them from your corrections.
    static let recognized = [
        "Bicep Curl", "Hammer Curl", "Reverse Curl", "Tricep Pushdowns", "Overhead Tricep Extensions",
        "Tricep Extensions", "Lateral Raise", "Shoulder Press",
        "Lat Pulldowns", "Lat Rows", "Chest Press", "Bench Press",
        "Chest Flies", "Incline Chest Press", "Ab Crunches", "Cable Crunches",
        "Rear Delt Flies", "Pull Ups", "Squats", "Deadlifts", "Front Raise",
        "Skull Crushers", "Tricep Kickbacks", "Wall Balls", "Box Jumps",
        "Burpees", "Dips", "Dumbbell Rows", "Jumping Jacks", "Kettlebell Swings",
        "Lunges", "Push Ups", "Russian Twists", "Sit Ups"
    ]

    /// Names the network can't say, by the one it says instead. The watch offers them for one tap,
    /// after any other name with a tenth of the score.
    static let alike = ["Bicep Curl": "Hammer Curl", "Lat Pulldowns": "Cable Crunches",
                        "Chest Press": "Bench Press", "Shoulder Press": "Incline Chest Press"]

    /// The name most easily mistaken for this one, whichever of the two the watch said.
    static func partner(of name: String) -> String? { alike[name] ?? alike.first { $0.value == name }?.key }

    /// The wrist stays still during these, so they are added by hand.
    static let byHand = ["Leg Press", "Leg Extensions", "Leg Curls", "Calf Raises", "Hip Thrusts"]

    /// Often done one arm at a time. Names someone added themselves may be too.
    static func oneArm(_ name: String) -> Bool { armWork.contains(name) || !(all + unnamed).contains(name) }
    private static let unnamed = ["Other", "Exercise"]
    /// Where the watch looks for the other arm by itself. Two-arm curls were most of its false alarms.
    static func otherArm(_ name: String) -> Bool { oneArm(name) && !curls.contains(name) }
    private static let curls: Set = ["Bicep Curl", "Hammer Curl", "Reverse Curl"]
    private static let armWork: Set = [
        "Dumbbell Rows", "Tricep Kickbacks", "Lateral Raise", "Front Raise", "Rear Delt Flies", "Bicep Curl",
        "Hammer Curl", "Reverse Curl", "Overhead Tricep Extensions", "Tricep Extensions", "Tricep Pushdowns",
        "Skull Crushers", "Shoulder Press", "Lat Rows", "Lat Pulldowns", "Chest Press", "Incline Chest Press", "Chest Flies"
    ]

    /// No weight to enter unless someone adds one.
    static let bodyweight: Set = ["Push Ups", "Pull Ups", "Dips", "Sit Ups", "Ab Crunches", "Burpees",
                                  "Jumping Jacks", "Box Jumps", "Russian Twists"]

    /// Where the weight dial starts the first time, so nobody turns it up from zero.
    static func firstWeight(_ name: String) -> Double {
        if bodyweight.contains(name) { return 0 }
        switch name {
        case "Squats", "Deadlifts", "Bench Press", "Leg Press", "Hip Thrusts": return 135
        case "Lat Pulldowns", "Lat Rows", "Chest Press", "Incline Chest Press", "Leg Extensions", "Leg Curls", "Calf Raises": return 80
        case "Tricep Pushdowns", "Cable Crunches", "Dumbbell Rows", "Shoulder Press", "Skull Crushers", "Kettlebell Swings": return 40
        default: return 20
        }
    }

    /// Letters, numbers, spaces and hyphens only, because names go into CSV files.
    static func valid(_ name: String) -> Bool {
        (1...36).contains(name.count) && name.first?.isLetter == true
            && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }
    }
}
