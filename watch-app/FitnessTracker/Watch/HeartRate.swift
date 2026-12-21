import HealthKit

enum HeartRate {
    private static let store = HKHealthStore()
    private static let type = HKQuantityType(.heartRate)

    static func requestAccess() async throws {
        try await store.requestAuthorization(toShare: [], read: [type])
    }

    static func samples(for recording: Recording) async -> [Pulse] {
        guard recording.includeHeartRate, let end = recording.end else { return [] }
        let interval = HKQuery.predicateForSamples(withStart: recording.start, end: end, options: .strictStartDate)
        let query = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: interval)],
            sortDescriptors: [SortDescriptor(\.startDate)]
        )
        let samples = (try? await query.result(for: store)) ?? []
        return samples.map {
            Pulse(date: $0.startDate, bpm: $0.quantity.doubleValue(for: .count().unitDivided(by: .minute())))
        }
    }
}
