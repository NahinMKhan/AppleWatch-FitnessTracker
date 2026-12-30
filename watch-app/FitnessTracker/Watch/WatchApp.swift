import SwiftUI
import WatchConnectivity
import WatchKit

/// Picks a workout back up if the app was closed in the middle of one.
final class WatchDelegate: NSObject, WKApplicationDelegate {
    func handleActiveWorkoutRecovery() { Task { @MainActor in LiveWorkout.shared.recover() } }
}

@main
struct FitnessWatchApp: App {
    @WKApplicationDelegateAdaptor private var delegate: WatchDelegate

    init() {
        Alerts.shared.activate()
        RecordingSync.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            SetView()
        }
        .backgroundTask(.watchConnectivity) {
            // Give the delegate time to handle receipts. watchOS kills the app, and any
            // workout with it, when this takes 15 seconds, so never wait for the last one.
            let start = Date()
            while WCSession.default.hasContentPending, -start.timeIntervalSinceNow < 5, !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }
}
