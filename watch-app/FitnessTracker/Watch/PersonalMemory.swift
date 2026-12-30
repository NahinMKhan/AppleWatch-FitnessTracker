import Foundation

/// Learns one person's movements from sets they have confirmed or corrected.
/// Unconfirmed guesses are never stored, so mistakes cannot reinforce themselves.
struct PersonalMemory: Codable, Equatable {
    static let limit = 6
    static let radius: Float = 0.8          // one person's sets of an exercise are about 0.2 apart
    static let strength = 10.0
    static let repeatBonus = 1.0
    static let hint = 0.05                  // another name this likely is worth a question
    static let twin = 0.05                  // two exercises this close look the same on this wrist
    static let weak = 0.5                   // farther than this, a confirmed set is a poor match
    private(set) var examples: [String: [[Float]]] = [:]
    private(set) var model: String?

    /// An app update with new weights makes older examples meaningless.
    func matching(_ id: String) -> PersonalMemory {
        if model == id { return self }
        var fresh = PersonalMemory()
        fresh.model = id
        return fresh
    }

    mutating func learn(_ name: String, features: [Float]) {
        guard !name.isEmpty, !features.isEmpty, features.allSatisfy(\.isFinite) else { return }
        examples[name] = Array(((examples[name] ?? []) + [features]).suffix(Self.limit))
    }

    /// A correction also removes that set from wherever it was learned before.
    mutating func forget(features: [Float]) {
        for name in Array(examples.keys) {
            examples[name]?.removeAll { $0 == features }
            if examples[name]?.isEmpty == true { examples[name] = nil }
        }
    }

    /// Mean distance to the two nearest confirmed sets.
    private func distance(_ x: [Float], _ sets: [[Float]]) -> Double? {
        let d = sets.filter { $0.count == x.count }.map { e -> Double in
            var sum: Float = 0
            for i in x.indices { sum += (x[i] - e[i]) * (x[i] - e[i]) }
            return Double((sum / Float(x.count)).squareRoot())
        }.sorted().prefix(2)
        return d.isEmpty ? nil : d.reduce(0, +) / Double(d.count)
    }

    /// Combines the network's evidence with this person's history and the
    /// exercise they just did, since most people repeat an exercise for several sets.
    func rank(score: [Double], features: [Float], names: [String], previous: String?) -> [Guess] {
        guard let top = score.max(), top.isFinite else { return [] }
        let total = top + log(score.reduce(0) { $0 + exp($1 - top) })
        var log = Dictionary(uniqueKeysWithValues: zip(names, score.map { $0 - total }))
        for (name, sets) in examples {
            guard let d = distance(features, sets), d < Double(Self.radius) else { continue }
            // A name the network never saw starts from a small prior.
            log[name] = (log[name] ?? -2) + Self.strength * (Double(Self.radius) - d)
        }
        if let previous, let value = log[previous] { log[previous] = value + Self.repeatBonus }
        let best = log.values.max()!
        let sum = log.values.reduce(0) { $0 + exp($1 - best) }
        return log.map { Guess(name: $0.key, probability: exp($0.value - best) / sum) }
            .sorted { ($0.probability, $1.name) > ($1.probability, $0.name) }
    }

    /// Whether to ask although the first guess scores well. The answer is learned, so only
    /// exercises that really look alike keep being asked about.
    func doubts(_ guesses: [Guess], score: [Double], features: [Float], names: [String], previous: String?) -> Bool {
        guard guesses.count > 1, let name = guesses.first?.name else { return false }
        // Never confirmed by this person, and something else is possible.
        guard let sets = examples[name], let d = distance(features, sets) else { return guesses[1].probability >= Self.hint }
        // A poor match, and the network alone sees a name this person never confirmed.
        if d > Self.weak, let top = score.max() {
            let total = score.reduce(0) { $0 + exp($1 - top) }
            let other = zip(names, score).filter { $0.0 != "Other" && $0.0 != name }.max { $0.1 < $1.1 }
            if let other, examples[other.0] == nil, exp(other.1 - top) / total >= Self.hint { return true }
        }
        // Two exercises this person does that look alike, such as an incline and a shoulder press.
        guard name != previous, d < Double(Self.radius) else { return false }
        return examples.contains { other, sets in
            guard other != name, let e = distance(features, sets) else { return false }
            return e < Double(Self.radius) && e < d + Self.twin
        }
    }
}
