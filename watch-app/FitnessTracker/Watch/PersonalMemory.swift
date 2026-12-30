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
    static let same = 0.15                  // closer than this, it is the same set measured again
    /// Names whose answers may mean another exercise that got its own name later: a hammer curl
    /// confirmed as Bicep Curl, a cable crunch as Ab Crunches. Raise `names` when adding to these.
    static let divided = ["Bicep Curl", "Ab Crunches"]
    static let names = 1
    private(set) var examples: [String: [[Float]]] = [:]
    private(set) var model: String?
    private(set) var knows: Int?            // `names` when these were learned

    /// An app update with new weights makes older examples meaningless, and one with
    /// new names makes some of them ambiguous.
    func matching(_ id: String) -> PersonalMemory {
        if model == id, knows == Self.names { return self }
        var kept = PersonalMemory()
        kept.model = id
        kept.knows = Self.names
        if model == id { kept.examples = examples.filter { !Self.divided.contains($0.key) } }
        return kept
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

    /// A name fixed on the phone. Its features come from the saved file, so they only nearly
    /// equal the ones learned on the wrist under the old name.
    mutating func correct(_ name: String, features: [Float]) {
        let near = examples.filter { $0.key != name }.values.joined()
            .map { ($0, distance(features, [$0]) ?? .infinity) }.min { $0.1 < $1.1 }
        if let near, near.1 < Self.same { forget(features: near.0) }
        learn(name, features: features)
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

    /// What this set alone says: log probabilities from the network and the grip.
    private func evidence(_ score: [Double], _ names: [String], _ grip: Grip?) -> [String: Double] {
        var all = Dictionary(uniqueKeysWithValues: zip(names, score))
        grip?.weigh(&all)
        let top = all.values.max()!, total = top + log(all.values.reduce(0) { $0 + exp($1 - top) })
        return all.mapValues { $0 - total }
    }

    /// Combines that evidence with this person's history and the
    /// exercise they just did, since most people repeat an exercise for several sets.
    func rank(score: [Double], features: [Float], names: [String], previous: String?, grip: Grip? = nil) -> [Guess] {
        guard let top = score.max(), top.isFinite else { return [] }
        var log = evidence(score, names, grip)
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
    func doubts(_ guesses: [Guess], score: [Double], features: [Float], names: [String], previous: String?, grip: Grip? = nil) -> Bool {
        guard guesses.count > 1, let name = guesses.first?.name else { return false }
        // Never confirmed by this person, and something else is possible.
        guard let sets = examples[name], let d = distance(features, sets) else { return guesses[1].probability >= Self.hint }
        // A poor match, and the set alone suggests a name this person never confirmed.
        if d > Self.weak, !score.isEmpty {
            let other = evidence(score, names, grip).filter { $0.key != "Other" && $0.key != name }.max { $0.value < $1.value }
            if let other, examples[other.key] == nil, exp(other.value) >= Self.hint { return true }
        }
        // Two exercises this person does that look alike, such as an incline and a shoulder press.
        guard name != previous, d < Double(Self.radius) else { return false }
        return examples.contains { other, sets in
            guard other != name, let e = distance(features, sets) else { return false }
            // Curls that look alike can still differ clearly in grip.
            return e < Double(Self.radius) && e < d + Self.twin && guesses.contains { $0.name == other && $0.probability >= 0.01 }
        }
    }
}
