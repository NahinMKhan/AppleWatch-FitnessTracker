import SwiftUI

@main
struct FitnessPhoneApp: App {
    var body: some Scene {
        WindowGroup {
            NavigationStack {
                ContentUnavailableView(
                    "No recordings yet",
                    systemImage: "applewatch",
                    description: Text("Recordings stay on your Apple Watch. Phone transfer is planned.")
                )
                .navigationTitle("Recordings")
            }
        }
    }
}
