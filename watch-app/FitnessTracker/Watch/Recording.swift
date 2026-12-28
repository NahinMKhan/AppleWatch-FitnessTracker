import Foundation

struct Load: Codable, Equatable {
    var weight: Double = 0
    var unit = "lb"

    var pounds: Load {
        guard unit == "kg" else { return self }
        let pounds = Measurement(value: weight, unit: UnitMass.kilograms).converted(to: .pounds).value
        return Load(weight: (pounds * 2).rounded() / 2)
    }

    var display: String {
        weight == 0 ? "Bodyweight" : "\(weight.formatted()) \(unit)"
    }
}

struct Workout: Codable {
    var participant = UUID()
    private(set) var id = UUID()
    var setCounts: [String: Int] = [:]
    var lastEnd: Date?

    func nextSet(for exercise: String) -> Int {
        setCounts[exercise, default: 0] + 1
    }

    mutating func finish(_ set: Recording) {
        guard set.session == id, let number = set.number else { return }
        setCounts[set.exercise] = number
        lastEnd = set.end
    }
}

struct Sample: Codable {
    let uptime: Double
    let values: [Double]
}

enum StopReason: String, CaseIterable, Codable {
    case failed = "Failed next rep"
    case form = "Form broke down"
    case target = "Reached target"
    case voluntary = "Stopped voluntarily"
    case other = "Other"
}

struct Review: Codable {
    var reps: Int?
    var rir: String?
    var reason: StopReason?

    var complete: Bool { reps != nil && rir != nil && reason != nil }
}

struct Pulse: Codable {
    let date: Date
    let bpm: Double
}

struct Recording: Codable {
    let id: UUID
    let participant: UUID
    let session: UUID
    var exercise: String
    var load: Load?
    var number: Int?
    var autoDetected: Bool?
    var suggestedExercise: String?
    var autoCurlCount: Int?
    var isAuto: Bool { autoDetected == true }
    var readyToSave: Bool {
        if isAuto { return number != nil }
        return load == nil || review.complete
    }
    let rest: Double?
    let start: Date
    let startUptime: Double
    let includeHeartRate: Bool
    var end: Date?
    var trigger = "manual"
    var samples: [Sample] = []
    var review = Review()

    init(workout: Workout, exercise: String, load: Load?, includeHeartRate: Bool,
         start: Date = Date(), uptime: Double = ProcessInfo.processInfo.systemUptime) {
        id = UUID()
        participant = workout.participant
        session = workout.id
        self.exercise = exercise
        self.load = load
        number = load == nil ? nil : workout.nextSet(for: exercise)
        rest = load == nil ? nil : workout.lastEnd.map { max(0, start.timeIntervalSince($0)) }
        self.start = start
        startUptime = uptime
        self.includeHeartRate = includeHeartRate
    }

    // All text fields originate from fixed choices, UUIDs or ISO timestamps.
    func csv(pulses: [Pulse]) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fields = [
            exercise, participant.uuidString, session.uuidString, id.uuidString,
            format.string(from: start), end.map(format.string(from:)) ?? "", trigger,
            number.map(String.init) ?? "", rest.map { String($0) } ?? "",
            load.map { String($0.weight) } ?? "", load?.unit ?? "",
            review.reps.map(String.init) ?? "", review.rir ?? "", review.reason?.rawValue ?? ""
        ]
        let metadata = fields.joined(separator: ",")
        var output = "label,participant_id,session_id,set_id,start_utc,end_utc,end_trigger,set_number,rest_s,weight,unit,completed_reps,reported_rir,stop_reason,uptime_s,elapsed_s,ax_g,ay_g,az_g,gx_rad_s,gy_rad_s,gz_rad_s,gravity_x_g,gravity_y_g,gravity_z_g,qx,qy,qz,qw,heart_rate_bpm,heart_rate_elapsed_s,recording_mode,suggested_exercise\n"
        let mode = isAuto ? "auto" : "collection"
        let suggestion = suggestedExercise ?? ""
        var pulseIndex = 0
        for sample in samples {
            let elapsed = sample.uptime - startUptime
            while pulseIndex < pulses.count && pulses[pulseIndex].date.timeIntervalSince(start) <= elapsed {
                pulseIndex += 1
            }
            let motion = sample.values.map { String($0) }.joined(separator: ",")
            var heart = ","
            if pulseIndex > 0 {
                let pulse = pulses[pulseIndex - 1]
                heart = "\(pulse.bpm),\(pulse.date.timeIntervalSince(start))"
            }
            output += "\(metadata),\(sample.uptime),\(elapsed),\(motion),\(heart),\(mode),\(suggestion)\n"
        }
        return output
    }
}

// Compare both clocks: system uptime can pause during sleep even when Date advances.
extension Recording {
    var incompleteMotion: Bool {
        guard let end, let first = samples.first, let last = samples.last else { return true }
        let duration = end.timeIntervalSince(start)
        guard duration > 0, first.uptime - startUptime <= 0.5,
              abs(duration - (last.uptime - startUptime)) <= 0.5,
              Double(samples.count) >= duration * 40 else { return true }
        return zip(samples, samples.dropFirst()).contains { a, b in
            b.uptime <= a.uptime || b.uptime - a.uptime > 0.25
        }
    }
}

// Gravity along the forearm. Establish the sign from the initial arm-down pose
// so a reversed watch orientation gives the same count.
struct CurlCounter {
    private enum Phase { case waiting, down, lifting, raised }
    private var phase: Phase = .waiting
    private var sign = 1.0
    private var filtered: Double?
    private var lastTime: Double?
    private var liftStart = 0.0
    private var topTime = 0.0
    private(set) var reps = 0

    mutating func add(time: Double, gravityX: Double) {
        guard time.isFinite, gravityX.isFinite else { return }
        let dt = time - (lastTime ?? time)
        if dt > 0.25 || dt <= 0 {
            phase = .waiting
            filtered = nil
        }
        lastTime = time
        let previous = filtered ?? gravityX
        let x = previous + (gravityX - previous) * dt / (0.055 + max(0, dt))
        filtered = x
        let angle = x * sign
        switch phase {
        case .waiting:
            if abs(x) >= 0.75 {
                sign = x < 0 ? -1 : 1
                phase = .down
            }
        case .down:
            if angle < 0.5 {
                liftStart = time
                phase = .lifting
            }
        case .lifting:
            if angle >= 0.65 { phase = .down }
            if angle <= -0.25 {
                topTime = time
                phase = .raised
            }
        case .raised:
            if angle >= 0.65 {
                if time - liftStart >= 0.45 && time - topTime >= 0.15 {
                    reps += 1
                }
                phase = .down
            }
        }
    }
}
