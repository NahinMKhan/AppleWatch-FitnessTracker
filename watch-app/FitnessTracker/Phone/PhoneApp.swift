import SwiftUI
import UIKit

@main
struct FitnessPhoneApp: App {
    @Environment(\.scenePhase) private var phase
    // Opt in for a single development launch. Never persist this preference.
    private let keepAwake = ProcessInfo.processInfo.environment["FITNESS_TEST_AWAKE"] == "1"
    @StateObject private var sync = RecordingSync.shared
    @StateObject private var store = HistoryStore.shared

    init() { RecordingSync.shared.activate() }

    var body: some Scene {
        WindowGroup {
            TabView {
                WorkoutsView(store: store)
                    .tabItem { Label("Workouts", systemImage: "figure.strengthtraining.traditional") }
                ProgressTab(store: store)
                    .tabItem { Label("Progress", systemImage: "chart.xyaxis.line") }
            }
            .alert("Sync issue", isPresented: Binding(get: { sync.error != nil }, set: { _ in sync.error = nil })) {
                Button("OK") {}
            } message: { Text(sync.error ?? "") }
            .alert("History", isPresented: Binding(get: { store.error != nil }, set: { _ in store.error = nil })) {
                Button("OK") {}
            } message: { Text(store.error ?? "") }
            .onChange(of: phase, initial: true) { _, state in
                UIApplication.shared.isIdleTimerDisabled = keepAwake && state == .active
                if state == .active { store.importRecordings() }
            }
            .tint(.green)
            .preferredColorScheme(.dark)
        }
    }
}
