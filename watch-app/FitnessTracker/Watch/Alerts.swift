import UserNotifications
import WatchKit

/// Strong taps that can be told apart without looking: one when a set is
/// logged, two when its name needs checking, three when rest is over.
enum Taps: Int {
    case logged = 1, check, restOver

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

    func activate() { center.delegate = self }

    func authorize() async { _ = try? await center.requestAuthorization(options: [.alert, .sound]) }

    func ask(about set: LoggedSet) {
        let names = [set.exercise] + set.alternatives
        let actions = names.map { UNNotificationAction(identifier: "name:" + $0, title: $0) }
        let category = "set-" + set.id.uuidString
        center.setNotificationCategories([UNNotificationCategory(identifier: category, actions: actions, intentIdentifiers: [])])
        let content = UNMutableNotificationContent()
        content.title = set.title
        content.body = "\(set.reps) reps. Which exercise was it?"
        content.sound = .default
        content.categoryIdentifier = category
        content.userInfo = ["set": set.id.uuidString]
        center.add(UNNotificationRequest(identifier: "check", content: content, trigger: nil))
    }

    func askToEnd(minutes: Int) {
        center.setNotificationCategories([UNNotificationCategory(
            identifier: Self.end, actions: [UNNotificationAction(identifier: Self.end, title: "End workout")], intentIdentifiers: [])])
        let content = UNMutableNotificationContent()
        content.title = "Still training?"
        content.body = "No sets for \(minutes) minutes."
        content.sound = .default
        content.categoryIdentifier = Self.end
        center.add(UNNotificationRequest(identifier: Self.end, content: content, trigger: nil))
    }

    func clear() { center.removeDeliveredNotifications(withIdentifiers: ["check", Self.end]) }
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
