import Combine
import HealthKit

/// Keeps the app running with the wrist down and, if wanted, records the
/// workout for Apple Health so it counts toward the Fitness rings.
@MainActor
final class HealthSession: NSObject, ObservableObject {
    enum Event { case running, ended, noted(String), failed(String) }

    @Published private(set) var heartRate: Double?
    @Published private(set) var calories: Double?
    @Published private(set) var paused = false     // from the system's own workout controls
    var onEvent: ((Event) -> Void)?

    private let store: HKHealthStore
    private let session: HKWorkoutSession
    private let builder: HKLiveWorkoutBuilder?

    private static let read: Set<HKObjectType> = [HKQuantityType(.heartRate), HKQuantityType(.activeEnergyBurned)]

    static func authorize(_ store: HKHealthStore, saving: Bool) async throws -> Bool {
        let type = HKObjectType.workoutType()
        try await store.requestAuthorization(toShare: [type], read: saving ? read : [])
        return store.authorizationStatus(for: type) == .sharingAuthorized
    }

    init(store: HKHealthStore, saving: Bool) throws {
        let config = HKWorkoutConfiguration()
        config.activityType = .traditionalStrengthTraining
        config.locationType = .indoor
        self.store = store
        session = try HKWorkoutSession(healthStore: store, configuration: config)
        builder = saving ? session.associatedWorkoutBuilder() : nil
        super.init()
        builder?.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: config)
        attach()
    }

    /// Takes over a session that outlived a crash.
    init(store: HKHealthStore, recovered: HKWorkoutSession, saving: Bool) {
        self.store = store
        session = recovered
        builder = saving ? recovered.associatedWorkoutBuilder() : nil
        super.init()
        builder?.dataSource = HKLiveWorkoutDataSource(healthStore: store, workoutConfiguration: recovered.workoutConfiguration)
        attach()
    }

    var startDate: Date? { session.startDate }
    var isRunning: Bool { session.state == .running }
    var state: String {
        switch session.state {
        case .notStarted: "not started"
        case .prepared: "prepared"
        case .running: "running"
        case .paused: "paused"
        case .stopped: "stopped"
        case .ended: "ended"
        @unknown default: "unknown"
        }
    }

    private func attach() {
        session.delegate = self
        builder?.delegate = self
    }

    func resume() { session.resume() }

    func start() {
        let now = Date()
        session.startActivity(with: now)
        builder?.beginCollection(withStart: now) { _, _ in }
    }

    /// Stops the sensors. The workout stays unsaved until `save` or `discard`.
    func stop(at date: Date) async {
        onEvent = nil
        session.delegate = nil
        builder?.delegate = nil
        session.end()
        try? await builder?.endCollection(at: date)
    }

    func save() async -> Bool {
        guard let builder else { return true }
        try? await builder.addMetadata([HKMetadataKeyIndoorWorkout: true])
        return (try? await builder.finishWorkout()) != nil
    }

    func discard() { builder?.discardWorkout() }
}

extension HealthSession: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didChangeTo toState: HKWorkoutSessionState,
                                    from fromState: HKWorkoutSessionState, date: Date) {
        Task { @MainActor in
            self.paused = toState == .paused
            switch toState {
            case .running: self.onEvent?(.running)
            case .paused: self.onEvent?(.noted("session paused"))
            case .ended, .stopped: self.onEvent?(.ended)
            default: break
            }
        }
    }

    /// Both watch buttons ask for a pause. Taking the watch off can press them, so this is only noted.
    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didGenerate event: HKWorkoutEvent) {
        guard event.type == .pauseOrResumeRequest else { return }
        Task { @MainActor in self.onEvent?(.noted("both buttons pressed")) }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        let replaced = (error as? HKError)?.code == .errorAnotherWorkoutSessionStarted, reason = error.localizedDescription
        Task { @MainActor in self.onEvent?(replaced ? .ended : .failed(reason)) }
    }
}

extension HealthSession: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(_ workoutBuilder: HKLiveWorkoutBuilder, didCollectDataOf types: Set<HKSampleType>) {
        let rate = workoutBuilder.statistics(for: HKQuantityType(.heartRate))?
            .mostRecentQuantity()?.doubleValue(for: .count().unitDivided(by: .minute()))
        let energy = workoutBuilder.statistics(for: HKQuantityType(.activeEnergyBurned))?
            .sumQuantity()?.doubleValue(for: .kilocalorie())
        Task { @MainActor in
            if let rate { self.heartRate = rate }
            if let energy { self.calories = energy }
        }
    }
}
