import Foundation

/// Every exercise that can be picked by name, on the watch and the iPhone.
enum Exercises {
    static let all = recognized + byHand

    /// The watch can name these from motion, or learn them from your corrections.
    static let recognized = [
        "Bicep Curl", "Tricep Pushdowns", "Overhead Tricep Extensions",
        "Tricep Extensions", "Lateral Raise", "Shoulder Press",
        "Lat Pulldowns", "Lat Rows", "Chest Press", "Bench Press",
        "Chest Flies", "Incline Chest Press", "Ab Crunches",
        "Rear Delt Flies", "Pull Ups", "Squats", "Deadlifts", "Front Raise",
        "Skull Crushers", "Tricep Kickbacks", "Wall Balls", "Box Jumps",
        "Burpees", "Dips", "Dumbbell Rows", "Jumping Jacks", "Kettlebell Swings",
        "Lunges", "Push Ups", "Russian Twists", "Sit Ups"
    ]

    /// The wrist stays still during these, so they are added by hand.
    static let byHand = ["Leg Press", "Leg Extensions", "Leg Curls", "Calf Raises", "Hip Thrusts"]

    /// No weight to enter unless someone adds one.
    static let bodyweight: Set = ["Push Ups", "Pull Ups", "Dips", "Sit Ups", "Ab Crunches", "Burpees",
                                  "Jumping Jacks", "Box Jumps", "Russian Twists"]

    /// Letters, numbers, spaces and hyphens only, because names go into CSV files.
    static func valid(_ name: String) -> Bool {
        (1...36).contains(name.count) && name.first?.isLetter == true
            && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }
    }
}
