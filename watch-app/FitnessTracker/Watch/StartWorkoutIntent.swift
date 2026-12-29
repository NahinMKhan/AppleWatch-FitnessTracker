import AppIntents

/// Lets Siri, Shortcuts and the Action button start a workout.
struct StartWorkoutIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Workout"
    static let description = IntentDescription("Starts tracking sets and reps.")
    static let openAppWhenRun = true

    @MainActor func perform() async throws -> some IntentResult {
        LiveWorkout.shared.start(heartRate: UserDefaults.standard.bool(forKey: "heartRate"))
        return .result()
    }
}

struct WorkoutShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartWorkoutIntent(), phrases: [
            "Start a workout in \(.applicationName)", "Start \(.applicationName)"
        ], shortTitle: "Start Workout", systemImageName: "figure.strengthtraining.traditional")
    }
}
