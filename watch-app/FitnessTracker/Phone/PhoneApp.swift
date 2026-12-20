import SwiftUI

@main
struct FitnessPhoneApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                ContentUnavailableView(
                    "No recordings yet",
                    systemImage: "applewatch",
                    description: Text("Try the set timer on your Apple Watch. This version does not save motion data.")
                )
                .navigationTitle("Recordings")
            }
        }
    }
}
