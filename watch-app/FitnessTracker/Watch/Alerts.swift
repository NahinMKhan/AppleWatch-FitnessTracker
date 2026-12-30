import UserNotifications
import WatchKit

/// Strong taps that can be told apart without looking: one when a set is
/// logged, two when its name needs checking, three when rest is over, four
/// when tracking stopped.
enum Taps: Int {
    case logged = 1, check, restOver, lost

    @MainActor func play() {
        Task {
            for i in 0..<rawValue {
                if i > 0 { try? await Task.sleep(for: .milliseconds(650)) }
                WKInterfaceDevice.current().play(.notification)
            }
        }
    }

    /// One light tap per repetition, for people who turn it on.
    @MainActor static func rep() { WKInterfaceDevice.current().play(.click) }
}

/// Notifications for when the watch shows something other than this app.
/// Inside the app the workout screen asks the same thing.
@MainActor
final class Alerts: NSObject {
    static let shared = Alerts()
    var onAnswer: ((UUID, String) -> Void)?
    var onEnd: (() -> Void)?

    private let center = UNUserNotificationCenter.current()
    private static let end = "end"
    private var asked: UUID?
    private let ending = UNNotificationCategory(
        identifier: Alerts.end, actions: [UNNotificationAction(identifier: Alerts.end, title: "End workout")], intentIdentifiers: [])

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
        content.body = "\(set.reps) reps · tap to check"
        content.sound = .default
        content.categoryIdentifier = category
        content.userInfo = ["set": set.id.uuidString]
        center.add(UNNotificationRequest(identifier: "check", content: content, trigger: nil))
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
        center.add(UNNotificationRequest(identifier: "blind", content: content, trigger: nil))
    }

    func seeing() { center.removeDeliveredNotifications(withIdentifiers: ["blind"]) }

    func clear() {
        asked = nil
        center.removeDeliveredNotifications(withIdentifiers: ["check", Self.end, "blind"])
    }

    /// The question stays until it is answered, even when more sets follow.
    func answered(_ id: UUID) {
        guard asked == id else { return }
        asked = nil
        center.removeDeliveredNotifications(withIdentifiers: ["check"])
    }

    func stillLifting() { center.removeDeliveredNotifications(withIdentifiers: [Self.end]) }
}

extension Alerts: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        await MainActor.run { WKApplication.shared().applicationState == .active ? [] : [.banner, .sound] }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        let set = (response.notification.request.content.userInfo["set"] as? String).flatMap(UUID.init)
        await MainActor.run {
            if action == Self.end { onEnd?() }
            if let set, action.hasPrefix("name:") { onAnswer?(set, String(action.dropFirst(5))) }
        }
    }
}
