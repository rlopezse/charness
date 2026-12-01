// macOS notifications: "Claude finished" when a turn ends, and "Claude needs your approval" when it stops to ask,
// while you aren't looking at that thread (Charness in the background, or another thread open). Clicking one brings Charness to the front with the thread open. macOS asks
// once for permission; after that it's in System Settings ▸ Notifications. The text is CharnessCore's
// ClientText.finishedNotice.

import AppKit
@preconcurrency import UserNotifications   // its callbacks aren't marked Sendable yet; only warnings otherwise

@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    /// Opens a thread (set by AppModel): what clicking a notification does.
    var onOpen: ((String) -> Void)?

    /// Notifications need a real app bundle. Run as the bare executable (from Xcode, `swift run`) there's none,
    /// and UNUserNotificationCenter would crash the app, so then there are simply no notifications.
    private let available = Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil

    func setUp() {
        guard available else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func post(threadId: String, title: String, body: String) {
        guard available else { return }
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in   // asks only the first time
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.userInfo = ["threadId": threadId]
            center.add(UNNotificationRequest(identifier: "finished-\(threadId)-\(UUID().uuidString)", content: content, trigger: nil))
        }
    }

    // a click: Charness to the front, the thread open
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["threadId"] as? String
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
            if let id { self.onOpen?(id) }
            completionHandler()
        }
    }

    // shown even when Charness is in front (it's only posted for a thread you aren't looking at)
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
