import SwiftUI
import WatchConnectivity
import Combine

@main
struct FitnessWatchApp: App {
    init() { RecordingSync.shared.activate() }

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
