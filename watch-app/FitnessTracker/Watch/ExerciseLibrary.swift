import Foundation

/// Label used by recordings that started without a chosen exercise.
enum AutoDetector {
    static let mode = "Auto Detect"
}

// Custom exercise names, and which motion counter fits each one best.
// Movements themselves are learned by PersonalMemory.
struct ExerciseLibrary: Codable {
    var names: [String] = []
    var errors: [String: [[String: Int]]] = [:]

    var profiles: [String: String] {
        var result = [String: String]()
        for name in Set(names).union(errors.keys) {
            if let history = errors[name], !history.isEmpty {
                func cost(_ profile: String) -> Int {
                    history.reduce(0) { $0 + ($1[profile] ?? 100) }
                }
                result[name] = RepCounters.additional.min { cost($0) < cost($1) }
            } else if names.contains(name) {
                result[name] = "Dumbbell Rows"
            }
        }
        return result
    }

    mutating func calibrate(_ name: String, samples: [Sample], reps: Int) {
        guard reps > 0, RepCounters()[name] == nil else { return }
        var counters = RepCounters()
        for sample in samples { counters.add(sample) }
        let error = Dictionary(uniqueKeysWithValues: RepCounters.additional.map {
            ($0, abs((counters[$0] ?? 0) - reps))
        })
        errors[name] = Array(((errors[name] ?? []) + [error]).suffix(6))
    }
}
