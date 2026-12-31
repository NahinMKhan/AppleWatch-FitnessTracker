import Combine
import CoreMotion
import Foundation
import HealthKit
import WatchKit

extension WristFrame {
    /// Core Motion's axes follow the case, so read how the watch is worn.
    static var current: WristFrame {
        let device = WKInterfaceDevice.current()
        return WristFrame(rightWrist: device.wristLocation == .right, turned: device.crownOrientation == .left)
    }
}

/// Start once, lift, end once. Sets, names, repetitions and rest are found
/// from motion. Nothing on this path needs the phone or a network.
@MainActor
final class LiveWorkout: ObservableObject {
    enum Phase { case idle, starting, running, summary }

    static let shared = LiveWorkout(recorder: .shared)
    /// Without a set for this long, ask. After as long again, end on its own.
    private static let quietMinutes: Double = {
        #if targetEnvironment(simulator)
        if let test = ProcessInfo.processInfo.environment["FITNESS_QUIET"].flatMap(Double.init) { return test }
        #endif
        return 15
    }()

    @Published private(set) var phase = Phase.idle
    @Published private(set) var live = WorkoutEngine.Live()
    @Published private(set) var liveStart: Date?
    @Published private(set) var restStart: Date?
    @Published private(set) var restOver = false
    /// Sets in the workout that was just saved, until the next one starts.
    @Published private(set) var saved: Int?
    private var savedSetIDs: [UUID] = []
    @Published private(set) var startedAt: Date?
    @Published private(set) var endedAt: Date?
    /// Set while no motion arrives. The screen must say so instead of showing a rest timer.
    @Published private(set) var blindSince: Date?
    @Published private(set) var rightWrist = false
    @Published private(set) var saving = false
    @Published private(set) var log = SetLog()
    @Published private(set) var health: HealthSession?
    @Published var message: String?

    private let recorder: MotionRecorder
    private let source = MotionSource()
    private let store = HKHealthStore()
    private var stream: MotionStream?
    private var restAlert: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var sentry: Task<Void, Never>?
    private var diary: WorkoutDiary?
    private var archive: ArchiveWriter?
    private var closing: Task<Void, Never>?
    private var includeHeartRate = false
    private var stopping: Task<Void, Never>?
    private var attempt = UUID()
    private var lastFound: UUID?
    private var told: LiveWorkoutStatus?        // what the phone heard last
    private var settled = false                 // no crashed workout is about to come back
    private var stillHere: Date?                // when someone said they are still training
    private var toldDenied = false
    private var writing: Task<Void, Never>?     // the save under way

    private var defaults: UserDefaults { .standard }
    private var saveToHealth: Bool { defaults.object(forKey: "saveToHealth") as? Bool ?? true }
    private var repTaps: Bool { defaults.bool(forKey: "repTaps") }
    var restTarget: Int { defaults.object(forKey: "restTarget") as? Int ?? 90 }

    private init(recorder: MotionRecorder) {
        self.recorder = recorder
        // A crash or empty battery must not lose finished sets.
        let saved = Drafts.load()
        if !saved.isEmpty {
            log = SetLog(saved)
            startedAt = log.sets.first?.start
            endedAt = log.sets.last?.end
            phase = .summary
            message = saved.count == 1 ? "Recovered 1 set from your last workout."
                : "Recovered \(saved.count) sets from your last workout."
        }
        Alerts.shared.onAnswer = { [weak self] in self?.rename($0, to: $1) }
        Alerts.shared.onEnd = { [weak self] in self?.end() }
        Alerts.shared.onKeepGoing = { [weak self] in
            self?.stillHere = Date()
            Alerts.shared.stillLifting()
        }
    }

    // MARK: Workout

    func start(heartRate: Bool) {
        guard phase == .idle else { return }
        guard source.isAvailable else {
            message = "Motion is unavailable. The workout did not start."
            return
        }
        guard prepareStream() else { return }
        phase = .starting
        includeHeartRate = heartRate
        let id = UUID()
        attempt = id
        Task {
            do {
                let allowed = try await HealthSession.authorize(store, saving: saveToHealth)
                guard attempt == id, phase == .starting else { return }
                guard allowed else {
                    fail("Tracking needs your permission. On your iPhone, open Health, tap your picture, then Apps, then FitnessTracker, and turn on Workouts.")
                    return
                }
                await Alerts.shared.authorize()
                guard attempt == id, phase == .starting else { return }
                let run = try HealthSession(store: store, saving: saveToHealth)
                adopt(run)
                run.start()
            } catch {
                if attempt == id { fail(error.localizedDescription) }
            }
        }
    }

    /// The system calls this when the app crashed during a workout and was reopened.
    func recover() {
        store.recoverActiveWorkoutSession { session, _ in
            guard let session else { return }
            Task { @MainActor in
                guard self.phase == .idle || self.phase == .summary, self.health == nil, self.prepareStream() else { return }
                self.message = nil
                self.phase = .starting
                self.adopt(HealthSession(store: self.store, recovered: session, saving: self.saveToHealth))
                self.beginMotion(resuming: true)
            }
        }
    }

    private func prepareStream() -> Bool {
        guard let net = MotionNet.bundled() else {
            message = "The exercise model is missing. Use Data Collection."
            return false
        }
        rightWrist = WKInterfaceDevice.current().wristLocation == .right
        recorder.memory = recorder.memory.matching(net.id)
        stream = MotionStream(WorkoutEngine(net: net, frame: .current, memory: recorder.memory), names: net.names)
        return true
    }

    private func adopt(_ run: HealthSession) {
        health = run
        run.onEvent = { [weak self, weak run] event in
            guard let self, let run, self.health === run else { return }
            switch event {
            case .running:
                self.diary?.event("session running")
                self.beginMotion(resuming: false)
            case .noted(let what):
                self.diary?.event(what)
            case .ended:
                // Another app took over the workout. Keep every set found so far.
                if self.phase == .running {
                    self.end()
                    self.message = "Another workout started, so this one ended. Your sets are kept."
                    if WKApplication.shared().applicationState != .active { Alerts.shared.stopped() }
                } else {
                    self.cancelStart()
                }
            case .failed(let reason):
                self.diary?.event("session failed: " + reason)
                if self.phase == .running {
                    self.end()
                    self.message = "The workout stopped. Your sets are kept."
                } else if self.phase == .starting {
                    self.fail("The workout didn’t start. Try again.")
                }
            }
        }
    }

    private func fail(_ reason: String) {
        cancelStart()
        message = reason
    }

    /// Leaving while a permission question is open. Once the session was asked to start, it still will.
    func leftWhileStarting() {
        if phase == .starting, health == nil { fail("The workout didn’t start. Tap Start workout again.") }
    }

    func cancelStart() {
        guard phase == .starting else { return }
        stopSensing()
        let run = health
        health = nil
        Task { await run?.stop(at: Date()); run?.discard() }
        phase = .idle
        publishToPhone()
    }

    private func stopSensing() {
        attempt = UUID()
        source.stop()
        restAlert?.cancel()
        watchdog?.cancel()
        sentry?.cancel()
        blindSince = nil
        Alerts.shared.clear()
        stream = nil
        live = .init()
        liveStart = nil
        restStart = nil
        lastFound = nil
    }

    private func beginMotion(resuming: Bool) {
        guard phase == .starting, let stream else { return }
        phase = .running
        settled = true
        endedAt = nil
        saved = nil
        savedSetIDs = []
        stillHere = nil
        toldDenied = false
        Alerts.shared.clear()
        WKInterfaceDevice.current().play(.start)
        if resuming {
            startedAt = health?.startDate ?? log.sets.first?.start ?? Date()
        } else {
            startedAt = Date()
            log = SetLog()
            recorder.newWorkout(for: recorder.workout.participant)
        }
        let files = RecordingFiles.beginWorkout()
        let device = WKInterfaceDevice.current()
        diary = WorkoutDiary(files.diary)
        archive = ArchiveWriter(url: files.motion, header: .init(
            workout: recorder.workout.id, person: recorder.workout.participant, start: Date(),
            uptime: ProcessInfo.processInfo.systemUptime, rightWrist: device.wristLocation == .right,
            crownLeft: device.crownOrientation == .left, model: recorder.memory.model ?? ""))
        diary?.event("motion starts", session: health?.state)
        source.start({ [weak self, archive] sample in
            archive?.add(sample)
            guard let (live, done) = stream.add(sample) else { return }
            Task { @MainActor in self?.update(live, done) }
        }, failed: { [weak self] reason in
            Task { @MainActor in
                self?.diary?.event("motion error: " + reason)
                // Without motion the screen says so in a few seconds. Only a missing permission needs more.
                if let self, !self.toldDenied, CMSensorRecorder.authorizationStatus() == .denied {
                    self.toldDenied = true         // every restart fails the same way
                    self.message = "FitnessTracker can’t read motion. Turn it on in Settings, under Privacy & Security, Motion & Fitness."
                }
            }
        })
        watchForQuiet()
        watchMotion()
        publishToPhone()
    }

    private func update(_ new: WorkoutEngine.Live, _ done: DetectedSet?) {
        guard phase == .running else { return }
        // Haptics disturb the pulse sensor, so stay quiet while it is recorded for the CSV.
        if repTaps, new.reps > live.reps, !includeHeartRate { Taps.rep() }
        let old = live
        if live != new { live = new }
        let start = new.start.map(date)
        if (start == nil) != (liveStart == nil) { liveStart = start }
        if start != nil { restAlert?.cancel(); restStart = nil }
        if let done { add(done) }
        followOtherArm(from: old, to: new, closed: done != nil)
        if old != new || done != nil { publishToPhone() }
    }

    /// Rest begins once both arms are done.
    private func followOtherArm(from old: WorkoutEngine.Live, to new: WorkoutEngine.Live, closed: Bool) {
        let began = new.otherArm && (closed || !old.otherArm)
        let ended = new.otherArmEnd != nil && (closed || new.otherArmEnd != old.otherArmEnd)
        if began || ended, let id = lastFound, log[id] != nil {
            diary?.event(began ? "other arm" : "other arm done")
            if log.noticeOtherArm(after: id) { store(id) }
            if log[id].map(isEachSide) == true {        // otherwise the person said it wasn't so
                restAlert?.cancel()
                restStart = nil
            }
        }
        // Nobody is lifting, so there is always a rest to show, also when what moved wasn't a set.
        if new.start == nil, !new.otherArm, restStart == nil, let last = log.sets.last {
            beginRest(from: max(last.end, new.otherArmEnd.map(date) ?? last.end))
        }
    }

    private func date(_ uptime: Double) -> Date {
        Date(timeIntervalSinceNow: uptime - ProcessInfo.processInfo.systemUptime)
    }

    private func add(_ found: DetectedSet) {
        let set = LoggedSet(found: found, start: date(found.start), end: date(found.end))
        // The same question twice in a row needs one strong tap, because one answer usually settles both.
        let asked = log.sets.last.map { $0.needsCheck && $0.exercise == set.exercise } ?? false
        log.add(set, earlier: recorder.load(for: set.exercise))
        store(set.id)
        lastFound = set.id
        // Whoever said "not one arm at a time" gets every set logged, small ones too.
        if !isEachSide(set), log.sets.contains(where: { $0.exercise == set.exercise && $0.eachSide == false }) { stream?.forgetLast() }
        stream?.previous = set.sure ? set.exercise : stream?.previous
        beginRest(from: set.end)
        guard phase == .running else { return }
        Alerts.shared.stillLifting()
        if set.needsCheck && !asked {
            tap(.check)
            Alerts.shared.ask(about: set, names: suggestions(for: set))
        } else {
            tap(.logged)
        }
    }

    private func tap(_ taps: Taps) {
        diary?.event("\(taps) taps")
        taps.play()
    }

    private func beginRest(from end: Date) {
        restStart = end
        restAlert?.cancel()
        let target = log.sets.last.map { restTarget(for: $0.exercise) } ?? restTarget
        let left = Double(target) + end.timeIntervalSinceNow
        restOver = target > 0 && left <= 0
        guard target > 0, left > 0 else { return }
        // The workout session keeps the app running, so a plain timer is enough.
        restAlert = Task { [weak self] in
            try? await Task.sleep(for: .seconds(left))
            guard !Task.isCancelled, let self, self.restStart != nil else { return }
            self.restOver = true
            tap(.restOver)
        }
    }

    /// Seconds of rest before the alert. An exercise can have its own.
    func restTarget(for exercise: String) -> Int {
        (defaults.dictionary(forKey: "restTargets") as? [String: Int])?[exercise] ?? restTarget
    }

    func setRestTarget(_ seconds: Int, for exercise: String) {
        var all = defaults.dictionary(forKey: "restTargets") as? [String: Int] ?? [:]
        all[exercise] = seconds
        defaults.set(all, forKey: "restTargets")
        if let restStart { beginRest(from: restStart) }
    }

    func applyRestPreference(seconds: Int, revision: Double) {
        guard [0, 45, 60, 90, 120, 180, 240].contains(seconds),
              revision.isFinite, revision > defaults.double(forKey: "phoneRestRevision") else { return }
        defaults.set(revision, forKey: "phoneRestRevision")
        defaults.set(seconds, forKey: "restTarget")
        refreshRestPreference()
    }

    func refreshRestPreference() {
        if phase == .running, let restStart { beginRest(from: restStart) }
        publishToPhone(force: true)
    }

    /// Forgetting to end a workout should not drain the battery or spoil its length.
    private func watchForQuiet() {
        watchdog = Task { [weak self] in
            var asked = false
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self, self.phase == .running else { return }
                // Without motion, a set that was under way never closes. It went quiet when motion stopped.
                let cut = self.live.start == nil ? nil : self.blindSince
                guard self.live.start == nil || cut != nil,
                      let last = cut ?? self.log.sets.last?.end ?? self.startedAt else { asked = false; continue }
                let quiet = -max(last, self.stillHere ?? last).timeIntervalSinceNow / 60
                if quiet < Self.quietMinutes { asked = false }
                if quiet >= Self.quietMinutes && !asked {
                    asked = true
                    // No taps of its own. Two would mean a name to check, and there is none.
                    Alerts.shared.askToEnd(minutes: Int(-last.timeIntervalSinceNow / 60))
                }
                if quiet >= 2 * Self.quietMinutes {
                    self.end(at: cut ?? self.log.sets.last?.end)
                    self.saveInBackground()
                    // Ending cancels this task, so wait in another.
                    Task {
                        await self.save()
                        if self.message == nil { self.message = "You stopped lifting, so the workout ended by itself." }
                    }
                    return
                }
            }
        }
    }

    /// Core Motion can go silent without an error, for example after the watch left the wrist.
    private func watchMotion() {
        sentry = Task { [weak self] in
            var watch = MotionWatch(), tick = MotionSource.now, minute = tick
            watch.woke(at: tick + 10)        // the first time, the system asks for permission
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self, self.phase == .running else { return }
                let now = MotionSource.now, state = self.health?.state
                if now - tick > 5 {
                    self.diary?.event("asleep for \(Int(now - tick)) s", session: state)
                    watch.woke(at: now)
                }
                tick = now
                switch watch.check(now: now, fresh: self.source.fresh, paused: self.health?.paused == true) {
                case .none: break
                case .resumeSession:
                    self.diary?.event("no motion, resuming", session: state)
                    self.health?.resume()
                case .restartMotion:
                    self.diary?.event("no motion, restart \(watch.tries)", session: state)
                    self.source.restart()
                }
                if watch.blind != (self.blindSince != nil) {
                    self.blindSince = watch.blind ? Date(timeIntervalSinceNow: self.source.fresh - now) : nil
                    self.diary?.event(watch.blind ? "blind" : "motion is back", session: state)
                    if watch.blind { tap(.lost); Alerts.shared.blind() } else { Alerts.shared.seeing() }
                }
                self.publishToPhone()       // sets are also changed on the watch itself
                if now - minute >= 60 {
                    self.diary?.minute(self.source.takeHealth(), seconds: now - minute, most: self.stream?.takeMost(), session: state)
                    minute = now
                }
            }
        }
    }

    /// Finishes the whole workout's motion and diary. They go to the phone once it is saved.
    private func closeFiles() {
        diary?.minute(source.takeHealth(), seconds: 0, most: stream?.takeMost(), session: health?.state)
        diary?.event("ended with \(log.sets.count) sets")
        diary = nil
        let archive = archive
        self.archive = nil
        closing = Task { await archive?.close() }
    }

    /// The watch is on the other arm than its settings say.
    func switchWrist() {
        rightWrist.toggle()
        diary?.event("switched to the \(rightWrist ? "right" : "left") wrist")
        stream?.switchWrist()
        live.otherWrist = false
    }

    /// After a crash the workout needs a moment to come back, so don't call it over yet.
    func linkIsUp() {
        Task {
            if !settled { try? await Task.sleep(for: .seconds(5)) }
            settled = true
            publishToPhone(force: true)
        }
    }

    /// Tells the phone what is new, and now and then that nothing is.
    func publishToPhone(force: Bool = false) {
        guard settled, phase != .starting else {
            // Too early to speak of a workout, but a rest time set on the phone can be confirmed.
            if force { RecordingSync.shared.publishLive(nil, keep: true) }
            return
        }
        let usual = eachSide
        let otherArm = live.otherArm && log.sets.last.map(isEachSide) == true
        let state: LiveWorkoutStatus.Phase
        if phase != .running { state = .ended }
        else if blindSince != nil { state = .interrupted }
        else if liveStart != nil || otherArm { state = .lifting }
        else if log.sets.last != nil { state = .resting }
        else { state = .ready }
        let completed = log.sets.map {
            LiveWorkoutStatus.SetSummary(id: $0.id, exercise: $0.exercise, reps: $0.reps, pounds: $0.load?.pounds.weight,
                                         eachSide: $0.eachSide ?? usual.contains($0.exercise) ? true : nil,
                                         needsCheck: $0.needsCheck ? true : nil)
        }
        let status = LiveWorkoutStatus(
            workout: recorder.workout.id, phase: state, exercise: liveStart == nil && otherArm ? "Other arm" : live.exercise, reps: live.reps,
            since: state == .lifting ? liveStart : restStart, lastSet: completed.last, completedSets: completed, updated: Date()
        )
        let news = force ? .more : status.news(since: told)
        guard news != .none else { return }
        told = status
        RecordingSync.shared.publishLive(status, keep: news == .more)
    }

    /// A set fixed on the phone while the workout runs.
    func correct(_ fix: LiveCorrection) -> Bool {
        guard phase == .running, fix.workout == recorder.workout.id, fix.isValid, let set = log[fix.set] else { return false }
        if let name = fix.name(guessed: set.needsCheck), name != set.exercise || fix.confirmed != nil {
            let known = (SetView.exercises + recorder.library.names).first { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
            if known == nil { _ = recorder.addExercise(name) }
            rename(set.id, to: known ?? name)
        }
        if let reps = fix.reps { setReps(reps, for: set.id) }
        if let pounds = fix.pounds { setLoad(Load(weight: pounds), for: set.id) }
        publishToPhone()
        return true
    }

    // MARK: Corrections

    private func store(_ id: UUID) { if let set = log[id] { Drafts.store(set) } }

    func rename(_ id: UUID, to name: String) {
        guard let set = log[id] else { return }
        log.rename(id, to: name, earlier: recorder.load(for: name))
        store(id)
        if !set.detected.features.isEmpty {
            recorder.memory.forget(features: set.detected.features)
            recorder.memory.learn(name, features: set.detected.features)
            stream?.memory = recorder.memory
            // The same answer may settle other sets.
            if let names = stream?.names ?? MotionNet.bundled()?.names {
                log.recheck(memory: recorder.memory, names: names) { [recorder] in recorder.load(for: $0) }.forEach {
                    store($0)
                    if log[$0]?.needsCheck == false { Alerts.shared.answered($0) }
                }
            }
        }
        if id == log.sets.last?.id {
            stream?.previous = name
            if let restStart { beginRest(from: restStart) }     // this exercise may need another rest
        }
        Alerts.shared.answered(id)
    }

    /// Other likely names, best first. Exercises from earlier workouts come up sooner.
    func suggestions(for set: LoggedSet) -> [String] { set.alternatives(known: recorder.done) }

    /// What this set of the exercise was in the workout before.
    func lastTime(_ name: String, set number: Int, unit: Bool = true, lead: String = "Last time") -> String? {
        PastSet.lastTime(recorder.past[name] ?? [], set: number, unit: unit, lead: lead)
    }

    /// Exercises from earlier workouts, most frequent first.
    var familiar: [String] { recorder.done.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key) }

    func setRepsLeft(_ left: String?, for id: UUID) {
        log.setRepsLeft(left, for: id)
        store(id)
    }

    /// One arm at a time. The choice is remembered for the next sets of the exercise.
    var eachSide: Set<String> { recorder.eachSide }
    func isEachSide(_ set: LoggedSet) -> Bool { set.eachSide ?? eachSide.contains(set.exercise) }
    func toggleEachSide(_ set: LoggedSet) {
        let on = !isEachSide(set)
        log.setEachSide(on, for: set.id, usual: eachSide.contains(set.exercise)).forEach(store)
        if on { recorder.eachSide.insert(set.exercise) } else { recorder.eachSide.remove(set.exercise) }
        guard !on, phase == .running else { return }
        if set.id == lastFound { stream?.forgetLast() }
        if set.id == log.sets.last?.id, liveStart == nil { beginRest(from: set.end) }
    }

    func confirm(_ id: UUID) { if let set = log[id] { rename(id, to: set.exercise) } }

    func setLoad(_ load: Load, for id: UUID) {
        log.setLoad(load, for: id).forEach(store)
        // Under a guess it could end up with the wrong exercise. Saving remembers the rest.
        if let set = log[id], !set.needsCheck { recorder.remember(load, for: set.exercise) }
    }

    func setReps(_ reps: Int, for id: UUID) {
        log.setReps(reps, for: id)
        store(id)
    }

    func remove(_ id: UUID) {
        let last = id == log.sets.last?.id
        if let set = log[id] { recorder.memory.forget(features: set.detected.features) }
        if id == lastFound { stream?.forgetLast() }
        log.remove(id)
        Drafts.remove(id)
        stream?.memory = recorder.memory
        Alerts.shared.answered(id)
        // The rest goes on from the set before, if there is one.
        if last, phase == .running, liveStart == nil {
            restAlert?.cancel()
            restStart = nil
            restOver = false
            if let end = log.sets.last?.end { beginRest(from: end) }
        }
    }

    /// For exercises that keep the wrist still. Repeats the last one added this way.
    func addByHand() -> UUID {
        let last = log.sets.last(where: \.byHand)
        let name = last?.exercise ?? Exercises.byHand[0]
        let set = LoggedSet(byHand: name, reps: last?.reps ?? 10, load: last?.load ?? recorder.load(for: name), at: endedAt ?? Date())
        log.add(set, earlier: nil)
        store(set.id)
        Alerts.shared.stillLifting()
        if phase == .running { beginRest(from: set.end) }
        return set.id
    }

    // MARK: Finish

    func end(at date: Date? = nil) {
        guard phase == .running else { return }
        source.stop()
        phase = .summary
        endedAt = date ?? Date()
        WKInterfaceDevice.current().play(.stop)
        if let last = stream?.finish() {
            add(last)
        } else if live.start != nil, let id = lastFound, log.noticeOtherArm(after: id) {
            store(id)       // what was under way was the other arm
        }
        closeFiles()
        stopSensing()
        publishToPhone()        // with the set that was still open
        let run = health, end = endedAt!
        stopping = Task { await run?.stop(at: end) }
        // Ended from a notification, there is no summary to leave and so nothing that would save it.
        if WKApplication.shared().applicationState == .background { saveInBackground() }
    }

    func forgetSaved() { saved = nil }

    /// Asks the system for the time to finish, also when a save has begun already.
    func saveInBackground() {
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Save workout") { expired in
            guard !expired else { return }
            let done = DispatchSemaphore(value: 0)
            Task { @MainActor in await LiveWorkout.shared.save(); done.signal() }
            done.wait()
        }
    }

    /// Whoever calls this during a save waits for that one.
    func save() async {
        if let writing { return await writing.value }
        let task = Task { await write() }
        writing = task
        await task.value
        writing = nil
    }

    /// Writes each set through the same CSV and phone sync used by Data Collection.
    private func write() async {
        guard phase == .summary else { return }
        saving = true
        defer { saving = false }
        await stopping?.value
        let past = log.past, loads = log.loads, count = log.sets.count
        do {
            for set in log.sets {
                let recording = recorder.recording(for: set, heartRate: includeHeartRate)
                let pulses = await HeartRate.samples(for: recording)
                try await Task.detached {
                    let url = RecordingFiles.url(recording.id)
                    try recording.csv(pulses: pulses).write(to: url, atomically: true, encoding: .utf8)
                    RecordingFiles.excludeFromBackup(url)
                }.value
                savedSetIDs.append(recording.id)
                recorder.finishLive(recording)
                log.remove(set.id)
                Drafts.remove(set.id)
            }
            if let run = health {
                // Nothing lifted means nothing worth a workout in Health.
                if recorder.workout.lastEnd == nil { run.discard() } else if await !run.save() {
                    message = "Your sets are saved, but Apple Health didn't accept the workout."
                }
            }
            recorder.remember(past)
            for (name, load) in loads { recorder.remember(load, for: name) }
            await closing?.value
            RecordingFiles.finishWorkouts()
            if !savedSetIDs.isEmpty {
                let summary = WorkoutCompletion(setIDs: savedSetIDs, savedAt: Date())
                let file = URL.documentsDirectory.appendingPathComponent(recorder.workout.id.uuidString + ".summary")
                if let data = try? JSONEncoder().encode(summary), (try? data.write(to: file, options: .atomic)) != nil {
                    RecordingFiles.excludeFromBackup(file)
                }
            }
            close()
            if count > 0 { saved = count; WKInterfaceDevice.current().play(.success) }
            RecordingSync.shared.sendPending()
        } catch {
            message = "Could not save every set. Try again. \(error.localizedDescription)"
        }
    }

    func discard() {
        log.sets.forEach { Drafts.remove($0.id) }
        // A new workout may start before these are gone.
        let run = health, stopped = stopping, writing = closing, files = RecordingFiles.workouts()
        Task {
            await stopped?.value
            run?.discard()
            await writing?.value
            files.forEach { try? FileManager.default.removeItem(at: $0) }
        }
        close()
    }

    private func close() {
        log = SetLog()
        health = nil
        startedAt = nil
        endedAt = nil
        phase = .idle
    }
}

/// One small file per finished set until the workout is saved.
private enum Drafts {
    private static let queue = DispatchQueue(label: "drafts", qos: .utility)
    private static let folder = URL.applicationSupportDirectory.appendingPathComponent("live", isDirectory: true)
    private static func url(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".json") }

    static func store(_ set: LoggedSet) {
        queue.async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(set).write(to: url(set.id), options: .atomic)
        }
    }

    static func remove(_ id: UUID) { queue.async { try? FileManager.default.removeItem(at: url(id)) } }

    static func load() -> [LoggedSet] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { try? JSONDecoder().decode(LoggedSet.self, from: Data(contentsOf: $0)) }
    }
}

/// Owns the engine on the sensor queue. The lock covers edits from the UI.
private final class MotionStream: @unchecked Sendable {
    let names: [String]
    private let lock = NSLock()
    private let engine: WorkoutEngine
    private var last = WorkoutEngine.Live()

    init(_ engine: WorkoutEngine, names: [String]) {
        self.engine = engine
        self.names = names
    }

    var memory: PersonalMemory {
        get { lock.withLock { engine.memory } }
        set { lock.withLock { engine.memory = newValue } }
    }

    var previous: String? {
        get { lock.withLock { engine.previous } }
        set { lock.withLock { engine.previous = newValue } }
    }

    /// Nil when nothing visible changed.
    func add(_ sample: Sample) -> (WorkoutEngine.Live, DetectedSet?)? {
        lock.withLock {
            let done = engine.add(sample)
            guard done != nil || engine.live != last else { return nil }
            last = engine.live
            return (last, done)
        }
    }

    func finish() -> DetectedSet? { lock.withLock { engine.finish() } }
    func takeMost() -> (active: Float, peak: Float) { lock.withLock { engine.takeMost() } }
    func switchWrist() { lock.withLock { engine.switchWrist() } }
    func forgetLast() { lock.withLock { engine.forgetLast() } }
}
