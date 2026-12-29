import SwiftUI
import WatchConnectivity
import WatchKit
import Combine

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
            // Allow the delegate to finish processing delivery receipts before suspension.
            let session = WCSession.default
            for await pending in session.publisher(for: \.hasContentPending).values {
                if !pending { break }
            }
        }
    }
}
