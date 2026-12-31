import Combine
import Foundation
import WatchConnectivity
#if os(iOS)
import UIKit
#endif

enum RecordingFiles {
    static func url(_ id: UUID) -> URL {
        URL.documentsDirectory.appendingPathComponent(id.uuidString + ".csv")
    }

    static func all() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: .documentsDirectory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "csv" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
    }

    /// Whole workouts and their diaries travel like recordings but are not sets.
    static let extras: Set = ["motion", "diary"]

    static func pending() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: .documentsDirectory, includingPropertiesForKeys: nil)
            .filter { accepts($0.lastPathComponent) }
    }

    /// Guards against odd names from the other device.
    static func accepts(_ name: String) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        return parts.count == 2 && UUID(uuidString: parts[0])?.uuidString == parts[0] && (parts[1] == "csv" || extras.contains(parts[1]) || parts[1] == "summary")
    }

    #if os(watchOS)
    private static let unfinished = URL.applicationSupportDirectory.appendingPathComponent("unfinished", isDirectory: true)

    /// Files being written stay out of the sync until the workout is over.
    static func beginWorkout() -> (motion: URL, diary: URL) {
        finishWorkouts()                     // left over from a crash
        try? FileManager.default.createDirectory(at: unfinished, withIntermediateDirectories: true)
        let name = UUID().uuidString
        return (unfinished.appendingPathComponent(name + ".motion"), unfinished.appendingPathComponent(name + ".diary"))
    }

    /// Files of the workout that just ended, and of any that crashed.
    static func workouts() -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: unfinished, includingPropertiesForKeys: nil)) ?? []
    }

    static func finishWorkouts() {
        for file in workouts() {
            let place = URL.documentsDirectory.appendingPathComponent(file.lastPathComponent)
            try? FileManager.default.moveItem(at: file, to: place)
            excludeFromBackup(place)
        }
    }
    #endif

    static func excludeFromBackup(_ file: URL) {
        var url = file
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}

struct WorkoutCompletion: Codable {
    let setIDs: [UUID]
    let savedAt: Date
}

final class RecordingSync: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = RecordingSync()
    @Published var error: String?

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                 error: Error?) {
        DispatchQueue.main.async {
            self.error = error?.localizedDescription
            #if os(watchOS)
            if activationState == .activated {
                self.sendPending()
                Task { @MainActor in
                    if let seconds = session.receivedApplicationContext["defaultRest"] as? Int,
                       let revision = session.receivedApplicationContext["restRevision"] as? Double {
                        LiveWorkout.shared.applyRestPreference(seconds: seconds, revision: revision)
                    }
                    LiveWorkout.shared.linkIsUp()
                }
            }
            #else
            self.receiveLive(session.receivedApplicationContext)
            self.sendRestPreference()
            #endif
        }
    }

    #if os(watchOS)
    @Published private(set) var pendingCount = 0
    private var sent: Set<String> = []       // an older phone app never confirms the newer kinds of files
    private var delivered = Set(UserDefaults.standard.stringArray(forKey: "delivered") ?? [])

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let seconds = applicationContext["defaultRest"] as? Int,
              let revision = applicationContext["restRevision"] as? Double else { return }
        Task { @MainActor in LiveWorkout.shared.applyRestPreference(seconds: seconds, revision: revision) }
    }

    /// A message shows up at once but wakes the iPhone app. What it should still find when it
    /// opens later is also kept for it.
    func publishLive(_ status: LiveWorkoutStatus?, keep: Bool) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        let session = WCSession.default
        let defaults = UserDefaults.standard
        var payload: [String: Any] = [
            "watchDefaultRest": defaults.object(forKey: "restTarget") as? Int ?? 90,
            "watchRestRevision": defaults.double(forKey: "phoneRestRevision")
        ]
        payload["liveWorkout"] = status.flatMap { try? JSONEncoder().encode($0) } ?? session.applicationContext["liveWorkout"] as? Data
        if keep { try? session.updateApplicationContext(payload) }
        if session.isReachable { session.sendMessage(payload, replyHandler: nil, errorHandler: nil) }
    }

    func sessionReachabilityDidChange(_ session: WCSession) {
        if session.isReachable { Task { @MainActor in LiveWorkout.shared.linkIsUp() } }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        guard let fix = LiveCorrection(message: message) else { replyHandler(["saved": false]); return }
        Task { @MainActor in replyHandler(["saved": LiveWorkout.shared.correct(fix)]) }
    }

    // Keep originals until and after the phone confirms durable storage.
    func sendPending(retry: Bool = false, resendAll: Bool = false) {
        do {
            if retry || resendAll { sent.removeAll() }
            if resendAll {
                delivered.removeAll()
                UserDefaults.standard.removeObject(forKey: "delivered")
            }
            let files = try RecordingFiles.pending().filter { !delivered.contains($0.lastPathComponent) }
            pendingCount = files.count
            guard !files.isEmpty, WCSession.isSupported() else { return }
            let session = WCSession.default
            guard session.activationState == .activated else { return }
            guard session.isCompanionAppInstalled else {
                error = "Install the companion on iPhone."
                return
            }
            error = nil
            let sending = Set(session.outstandingFileTransfers.map { $0.file.fileURL.lastPathComponent })
            // Sets first, so the workout shows up on the iPhone before its large motion file.
            let small = files.filter { !RecordingFiles.extras.contains($0.pathExtension) }
            for file in small + files.filter({ RecordingFiles.extras.contains($0.pathExtension) }) where !sending.contains(file.lastPathComponent) && !sent.contains(file.lastPathComponent) {
                session.transferFile(file, metadata: ["name": file.lastPathComponent])
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// A month of workouts can fill hundreds of megabytes. Only files that the
    /// phone confirmed storing are ever removed.
    private func removeOldRecordings() {
        let limit = Date(timeIntervalSinceNow: -30 * 24 * 60 * 60)
        for file in (try? RecordingFiles.pending()) ?? [] where delivered.contains(file.lastPathComponent) {
            if let made = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate, made < limit {
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        if let id = (userInfo["corrected"] as? String).flatMap(UUID.init), let exercise = userInfo["exercise"] as? String {
            let pounds = userInfo["pounds"] as? Double, person = userInfo["person"] as? String
            let named = userInfo["named"] as? Bool ?? true
            Task { @MainActor in
                // Someone else may be wearing the watch by now.
                guard person == MotionRecorder.shared.workout.participant.uuidString else { return }
                await MotionRecorder.shared.apply(correction: id, exercise: exercise, pounds: pounds, named: named)
            }
            return
        }
        guard let name = userInfo["stored"] as? String else { return }
        DispatchQueue.main.async {
            if self.delivered.insert(name).inserted {
                UserDefaults.standard.set(Array(self.delivered), forKey: "delivered")
                self.pendingCount = max(0, self.pendingCount - 1)
                self.removeOldRecordings()
            }
        }
    }

    func session(_ session: WCSession, didFinish fileTransfer: WCSessionFileTransfer, error: Error?) {
        let name = fileTransfer.file.fileURL.lastPathComponent
        DispatchQueue.main.async {
            if let error { self.error = error.localizedDescription } else { self.sent.insert(name) }
        }
    }

    func sessionCompanionAppInstalledDidChange(_ session: WCSession) {
        DispatchQueue.main.async { self.sendPending(retry: true) }
    }

    #else
    func setRestPreference(_ seconds: Int) {
        UserDefaults.standard.set(seconds, forKey: "phoneDefaultRest")
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "phoneRestRevision")
        sendRestPreference()
    }

    private func sendRestPreference() {
        let defaults = UserDefaults.standard
        let revision = defaults.double(forKey: "phoneRestRevision")
        guard revision > 0, WCSession.isSupported(),
              WCSession.default.activationState == .activated else { return }
        do {
            try WCSession.default.updateApplicationContext([
                "defaultRest": defaults.integer(forKey: "phoneDefaultRest"),
                "restRevision": revision
            ])
        } catch { self.error = "Couldn’t sync the rest timer. \(error.localizedDescription)" }
    }

    @Published private(set) var liveWorkout: LiveWorkoutStatus?

    private func receiveLive(_ payload: [String: Any]) {
        let status = (payload["liveWorkout"] as? Data).flatMap { try? JSONDecoder().decode(LiveWorkoutStatus.self, from: $0) }
        let watchRest = payload["watchDefaultRest"] as? Int
        let revision = payload["watchRestRevision"] as? Double
        DispatchQueue.main.async {
            let defaults = UserDefaults.standard
            if let watchRest, let revision, revision >= defaults.double(forKey: "phoneRestRevision") {
                defaults.set(watchRest, forKey: "phoneDefaultRest")
                defaults.set(revision, forKey: "confirmedRestRevision")
            }
            guard let status else { return }
            if let previous = self.liveWorkout, previous.updated >= status.updated { return }
            self.liveWorkout = status
            // Not from a view: iOS may wake the app for this without showing one.
            WorkoutActivityController.shared.receive(status, mayStart: UIApplication.shared.applicationState == .active)
        }
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        receiveLive(applicationContext)
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        receiveLive(message)
    }

    func correctLiveSet(_ fix: LiveCorrection, completion: @escaping (Bool) -> Void) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated,
              WCSession.default.isReachable else { completion(false); return }
        WCSession.default.sendMessage(fix.message, replyHandler: { reply in
            let saved = reply["saved"] as? Bool == true
            DispatchQueue.main.async { completion(saved) }
        }, errorHandler: { _ in
            DispatchQueue.main.async { completion(false) }
        })
    }

    /// Tells the watch about a name or weight fixed on the phone. It learns only names someone chose or confirmed.
    /// Only the latest set of a lift changes the weight the watch suggests next.
    func sendCorrection(_ entry: SetEntry, latest: Bool, named: Bool) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated else { return }
        var fix: [String: Any] = ["corrected": entry.id.uuidString, "exercise": entry.exercise, "person": entry.person, "named": named]
        if latest { fix["pounds"] = entry.pounds }
        WCSession.default.transferUserInfo(fix)
    }

    func sessionDidBecomeInactive(_ session: WCSession) {
        DispatchQueue.main.async { self.liveWorkout = nil }
    }
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    func session(_ session: WCSession, didReceive file: WCSessionFile) {
        guard let name = file.metadata?["name"] as? String, RecordingFiles.accepts(name) else { return }
        do {
            let destination = URL.documentsDirectory.appendingPathComponent(name)
            // WatchConnectivity removes its temporary file as soon as this callback returns.
            if !FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.moveItem(at: file.fileURL, to: destination)
                RecordingFiles.excludeFromBackup(destination)
            }
            session.transferUserInfo(["stored": name])
            DispatchQueue.main.async { HistoryStore.shared.importRecordings() }
        } catch {
            DispatchQueue.main.async { self.error = "Could not store recording. \(error.localizedDescription)" }
        }
    }
    #endif
}
