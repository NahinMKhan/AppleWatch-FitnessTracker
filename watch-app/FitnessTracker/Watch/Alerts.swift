import UserNotifications
import WatchKit

/// Strong taps that can be told apart without looking: one when a set is
/// logged, two when its name needs checking, three when rest is over, four
/// when tracking stopped.
enum Taps: Int {
    case logged = 1, check, restOver, lost
    private static let gap = 0.65

    /// Not `.notification`: it feels like any other app's, and it is so long, above all with
    /// Prominent Haptics on, that each tap would cut off the one before. This one is over in 0.6 s.
    @MainActor func play() {
        Task {
            for i in 0..<rawValue {
                if i > 0 { try? await Task.sleep(for: .seconds(Self.gap)) }
                WKInterfaceDevice.current().play(.directionUp)
            }
        }
    }

    /// Shows a notification once these taps are over, because its own haptic would hide them.
    var after: UNTimeIntervalNotificationTrigger { .init(timeInterval: Double(rawValue) * Self.gap + 0.5, repeats: false) }

    /// One light tap per repetition, for people who turn it on.
    @MainActor static func rep() { WKInterfaceDevice.current().play(.click) }
}

/// Notifications for when the watch shows something other than this app.
/// The workout screen asks the same things, except whether someone is still training.
@MainActor
final class Alerts: NSObject {
    static let shared = Alerts()
    var onAnswer: ((UUID, String) -> Void)?
    var onEnd: (() -> Void)?
    var onKeepGoing: (() -> Void)?

    private let center = UNUserNotificationCenter.current()
    private static let end = "end"
    private var asked: UUID?
    private let ending = UNNotificationCategory(
        identifier: Alerts.end, actions: [UNNotificationAction(identifier: "keep", title: "Keep going"),
                                          UNNotificationAction(identifier: Alerts.end, title: "End workout")], intentIdentifiers: [])

    func activate() { center.delegate = self }

    func authorize() async { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }

    func ask(about set: LoggedSet, names others: [String]) {
        let names = [set.exercise] + others
        let actions = names.map { UNNotificationAction(identifier: "name:" + $0, title: $0) }
        let category = "set-" + set.id.uuidString
        center.setNotificationCategories([ending, UNNotificationCategory(identifier: category, actions: actions, intentIdentifiers: [])])
        asked = set.id
        let content = UNMutableNotificationContent()
        content.title = set.title
        content.body = "\(set.reps == 1 ? "1 rep" : "\(set.reps) reps"). Tap the right name."
        content.sound = .default
        content.categoryIdentifier = category
        content.userInfo = ["set": set.id.uuidString]
        center.add(UNNotificationRequest(identifier: "check", content: content, trigger: Taps.check.after))
    }

    func askToEnd(minutes: Int) {
        if asked == nil { center.setNotificationCategories([ending]) }
        let content = UNMutableNotificationContent()
        content.title = "Still training?"
        content.body = "No sets for \(minutes) minutes."
        content.sound = .default
        content.categoryIdentifier = Self.end
        center.add(UNNotificationRequest(identifier: Self.end, content: content, trigger: nil))
    }

    func blind() {
        let content = UNMutableNotificationContent()
        content.title = "Not tracking"
        content.body = "The motion sensors stopped. The app keeps trying to restart them."
        content.sound = .default
        center.add(UNNotificationRequest(identifier: "blind", content: content, trigger: Taps.lost.after))
    }

    func seeing() { remove("blind") }

    /// The app may be behind the one that took over.
    func stopped() {
        let content = UNMutableNotificationContent()
        content.title = "Tracking stopped"
        content.body = "Another workout started on this watch. Your sets are kept."
        content.sound = .default
        center.add(UNNotificationRequest(identifier: "stopped", content: content, trigger: nil))
    }

    func clear() {
        asked = nil
        remove("check", Self.end, "blind", "stopped")
    }

    /// The question stays until it is answered, even when more sets follow.
    func answered(_ id: UUID) {
        guard asked == id else { return }
        asked = nil
        remove("check")
    }

    func stillLifting() { remove(Self.end) }

    /// Also those still waiting for the taps to finish.
    private func remove(_ ids: String...) {
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
    }
}

extension Alerts: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let id = notification.request.identifier
        return await MainActor.run {
            // With the arm down the app is inactive but still on screen, where a banner would cover its own question.
            let state = WKApplication.shared().applicationState
            let shown = id == "check" ? state != .background : id == "blind" && state == .active
            return shown ? [] : [.banner, .sound]
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier, about = response.notification.request.identifier
        let set = (response.notification.request.content.userInfo["set"] as? String).flatMap(UUID.init)
        await MainActor.run {
            if action == Self.end { onEnd?() } else if about == Self.end { onKeepGoing?() }
            if let set, action.hasPrefix("name:") { onAnswer?(set, String(action.dropFirst(5))) }
        }
    }
}
