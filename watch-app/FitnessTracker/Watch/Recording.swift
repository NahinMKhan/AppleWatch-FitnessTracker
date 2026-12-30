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
    var addedByHand: Bool? // No motion, only what was typed in
    var suggestedExercise: String?
    var labelConfirmed: Bool? // False when an automatic name was never checked
    var nameSure: Bool?             // the watch was confident, even if nobody checked
    var eachSide: Bool?             // the other arm did the same
    var slowdown: Int?              // percent the last repetitions were slower
    var autoCurlCount: Int? // Legacy drafts
    var estimatedReps: [String: Int]?

    func estimate(for label: String) -> Int? {
        estimatedReps?[label] ?? (label == "Bicep Curl" ? autoCurlCount : nil)
    }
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

    init(id: UUID = UUID(), workout: Workout, exercise: String, load: Load?, includeHeartRate: Bool,
         start: Date = Date(), uptime: Double = ProcessInfo.processInfo.systemUptime) {
        self.id = id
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
        var output = "label,participant_id,session_id,set_id,start_utc,end_utc,end_trigger,set_number,rest_s,weight,unit,completed_reps,reported_rir,stop_reason,uptime_s,elapsed_s,ax_g,ay_g,az_g,gx_rad_s,gy_rad_s,gz_rad_s,gravity_x_g,gravity_y_g,gravity_z_g,qx,qy,qz,qw,heart_rate_bpm,heart_rate_elapsed_s,recording_mode,suggested_exercise,label_confirmed,name_sure,each_side,last_reps_slower_percent\n"
        let mode = addedByHand == true ? "manual" : isAuto ? "auto" : "collection"
        let suggestion = suggestedExercise ?? ""
        let checked = labelConfirmed.map { $0 ? "1" : "0" } ?? ""
        let sure = nameSure.map { $0 ? "1" : "0" } ?? ""
        let more = "\(eachSide.map { $0 ? "1" : "0" } ?? ""),\(slowdown.map(String.init) ?? "")"
        var pulseIndex = 0
        // A set added by hand still needs one row to carry its details.
        let rows = samples.isEmpty && addedByHand == true
            ? [Sample(uptime: startUptime, values: Array(repeating: 0, count: 13))] : samples
        for sample in rows {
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
            output += "\(metadata),\(sample.uptime),\(elapsed),\(motion),\(heart),\(mode),\(suggestion),\(checked),\(sure),\(more)\n"
        }
        return output
    }
}

extension Recording {
    /// Reads motion back from a saved recording.
    static func samples(csv: String) -> [Sample] {
        let lines = csv.split(separator: "\n")
        let header = lines.first?.split(separator: ",") ?? []
        guard let time = header.firstIndex(of: "uptime_s"), let first = header.firstIndex(of: "ax_g") else { return [] }
        return lines.dropFirst().compactMap { line in
            let cells = line.split(separator: ",", omittingEmptySubsequences: false)
            guard cells.count == header.count, let t = Double(cells[time]) else { return nil }
            let values = cells[first..<first + 13].compactMap { Double($0) }
            return values.count == 13 ? Sample(uptime: t, values: values) : nil
        }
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
    private let excursion: Double
    private let returnLevel: Double

    private let returnHold: Double

    init(excursion: Double = -0.25, returnLevel: Double = 0.65, returnHold: Double = 0) {
        self.returnHold = returnHold
        self.excursion = excursion
        self.returnLevel = returnLevel
    }

    private enum Phase { case waiting, down, lifting, raised, confirming(Double) }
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
            if angle >= returnLevel { phase = .down }
            if angle <= excursion {
                topTime = time
                phase = .raised
            }
        case .raised:
            if angle >= returnLevel {
                phase = .down
                guard time - liftStart >= 0.45, time - topTime >= 0.15 else { return }
                if returnHold > 0 {
                    phase = .confirming(time)
                } else {
                    reps += 1
                }
            }
        case .confirming(let since):
            // A wrist moving out of position can cross the return threshold
            // briefly. Require a sustained return with some tolerance for noise.
            if angle < returnLevel - 0.07 {
                phase = .waiting
            } else if time - since >= returnHold {
                reps += 1
                phase = .down
            }
        }
    }
}

// The forearm stays upright during a press. Use alternating acceleration
// along gravity, ignoring isolated spikes and the transition into position.
struct PressCounter {
    private var previous: Double?
    private var uprightSince: Double?
    private var filtered = 0.0
    private var drive: Double?
    private var lastRep: Double?
    private(set) var reps = 0

    mutating func add(_ sample: Sample) {
        let v = sample.values
        let time = sample.uptime
        let dt = time - (previous ?? time)
        previous = time
        let vertical = -(v[0]*v[6] + v[1]*v[7] + v[2]*v[8])
        guard dt > 0, dt <= 0.25, abs(v[6]) >= 0.62, vertical.isFinite else {
            filtered = 0
            drive = nil
            uprightSince = nil
            return
        }
        if uprightSince == nil { uprightSince = time }
        filtered += (vertical - filtered) * dt / (0.075 + dt)
        guard time - (uprightSince ?? time) >= 0.25 else { return }
        if let start = drive {
            if time - start > 2.6 {
                drive = nil
            } else if filtered < -0.13 {
                drive = nil
                if time - start >= 0.23 && time - (lastRep ?? -.infinity) >= 0.75 {
                    reps += 1
                    lastRep = time
                }
            }
        } else if filtered > 0.13 {
            drive = time
        }
    }
}

/// Keep all four estimates for Auto Detect so a correction needs no replay.
// Count a full forearm tilt and return while the hand stays planted.
// Magnitudes accommodate mirrored wrist orientations.
private struct PushUpCounter {
    private var ready = false
    private var bentAt: Double?
    private var last = -Double.infinity
    private(set) var count = 0

    mutating func add(_ sample: Sample) {
        let x = abs(sample.values[6]), y = abs(sample.values[7])
        let t = sample.uptime
        if x < 0.75 || t - last > 0.25 {
            ready = false
            bentAt = nil
        }
        last = t
        if x >= 0.95 && y <= 0.12 {
            if let start = bentAt, (0.25...6).contains(t - start) {
                count += 1
            }
            ready = true
            bentAt = nil
        } else if ready && y >= 0.23 {
            bentAt = t
            ready = false
        }
    }
}

struct RepCounters {
    private static let profiles: [String: MotionPeak] = [
        "Squats": MotionPeak(false, 0.2, 1.6),
        "Burpees": MotionPeak(false, 1.2, 2),
        "Chest Press": MotionPeak(false, 0.1, 1.6),
        "Lunges": MotionPeak(false, 0.2, 2),
        "Dips": MotionPeak(true, 0.35, 1.3),
        "Dumbbell Rows": MotionPeak(true, 0.1, 1.6),
        "Jumping Jacks": MotionPeak(true, 1.2, 0.8),
        "Kettlebell Swings": MotionPeak(true, 1.2, 1.6),
        "Push Ups": MotionPeak(true, 0.55, 1),
        "Russian Twists": MotionPeak(true, 1.8, 0.38),
        "Sit Ups": MotionPeak(true, 0.8, 1.6)
    ]
    static let additional: [String] = profiles.keys.sorted()
    private var peaks = additional.compactMap { profiles[$0] }
    private var smooth: SIMD2<Double>?
    var personal: [String: String] = [:]

    private var pushUps = PushUpCounter()
    private var curls = CurlCounter()
    private var raises = CurlCounter(excursion: 0.24, returnLevel: 0.76)
    private var extensions = CurlCounter(excursion: 0.28, returnLevel: 0.79, returnHold: 0.16)
    private var presses = PressCounter()

    subscript(exercise: String?) -> Int? {
        switch exercise {
        case "Push Ups": return pushUps.count
        case "Bicep Curl", "Hammer Curl", "Reverse Curl": return curls.reps
        case "Lateral Raise": return raises.reps
        case "Overhead Tricep Extensions": return extensions.reps
        case "Shoulder Press": return presses.reps
        default:
            guard let name = exercise else { return nil }
            if let mapped = personal[name], Self.additional.contains(mapped) { return self[mapped] }
            guard let i = Self.additional.firstIndex(of: name) else { return nil }
            return peaks[i].count
        }
    }

    var estimates: [String: Int] {
        var counts = ["Bicep Curl": curls.reps, "Hammer Curl": curls.reps, "Reverse Curl": curls.reps, "Lateral Raise": raises.reps,
         "Overhead Tricep Extensions": extensions.reps, "Shoulder Press": presses.reps]
        for name in Self.additional + Array(personal.keys) { counts[name] = self[name] }
        return counts
    }

    mutating func add(_ sample: Sample) {
        let x = sample.values[6]
        curls.add(time: sample.uptime, gravityX: x)
        raises.add(time: sample.uptime, gravityX: x)
        extensions.add(time: sample.uptime, gravityX: x)
        presses.add(sample)
        pushUps.add(sample)
        let v = sample.values
        let a = SIMD3(v[0]+v[6], v[1]+v[7], v[2]+v[8])
        let w = SIMD3(v[3], v[4], v[5])
        let signal = SIMD2(sqrt((a*a).sum()), sqrt((w*w).sum()))
        let filtered = (smooth ?? signal) * 0.8 + signal * 0.2
        smooth = filtered
        for i in peaks.indices {
            let value = peaks[i].rotation ? filtered.y : filtered.x
            peaks[i].add(value, time: sample.uptime)
        }
    }
}

enum RepFeedback {
    static func shouldTap(previous: Int?, current: Int?, sameExercise: Bool, heartRate: Bool) -> Bool {
        guard sameExercise, !heartRate, let previous, let current else { return false }
        return current > previous
    }
}

// Hysteresis on smoothed total acceleration or angular speed. Require a
// reversal before re-arming, even when the minimum cycle time has elapsed.
private struct MotionPeak {
    let rotation: Bool
    let excursion, interval: Double
    var high = 0.0, low = 0.0
    var rising = true
    var last = -Double.infinity
    var count = 0

    init(_ rotation: Bool, _ excursion: Double, _ interval: Double) {
        self.rotation = rotation
        self.excursion = excursion
        self.interval = interval
    }

    mutating func add(_ value: Double, time: Double) {
        if rising {
            high = max(high, value)
            if high - value >= excursion {
                if time - last >= interval - 0.0001 {
                    count += 1
                    last = time
                }
                rising = false
                low = value
            }
        } else {
            low = min(low, value)
            if value - low >= excursion {
                rising = true
                high = value
            }
        }
    }
}
