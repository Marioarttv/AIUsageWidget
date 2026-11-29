import AppKit
import UserNotifications
import CryptoKit
import UsageCore

@MainActor
final class Notifications: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    var onOpen: (() -> Void)?
    /// Opens the Subscriptions & Credits window, for credit alerts.
    var onOpenSubscriptions: (() -> Void)?
    override init() { super.init(); center.delegate = self }

    func permission(request: Bool = false) async -> UNAuthorizationStatus {
        let settings = await center.notificationSettings()
        if request && settings.authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
            return await center.notificationSettings().authorizationStatus
        }
        return settings.authorizationStatus
    }

    func send(_ events: [UsageAlert]) async -> [String] {
        let status = await permission()
        guard status == .authorized || status == .provisional else { return [] }
        var accepted: [String] = []
        var sources: [String] = []
        for event in events where !sources.contains(event.sourceID) { sources.append(event.sourceID) }
        for source in sources {
            for kind in [UsageAlert.Kind.low, .reset] {
                let group = events.filter { $0.sourceID == source && $0.kind == kind }
                guard let first = group.first else { continue }
                // Names the account when several ChatGPT sign-ins are tracked.
                let name = first.account.map { first.provider.title + " · " + $0 } ?? first.provider.title
                let content = UNMutableNotificationContent()
                content.title = kind == .low ? "\(name): less than 10% remaining" : "\(name) usage reset"
                content.body = group.map { event in
                    kind == .low ? "\(event.label): \(Int(event.remaining.rounded(.down)))% left."
                        : "\(event.label) has reset · \(Int(event.remaining.rounded(.down)))% remaining."
                }.joined(separator: "\n")
                content.sound = .default
                content.threadIdentifier = source
                let digest = SHA256.hash(data: Data(group.map(\.id).sorted().joined(separator: "|").utf8))
                let identifier = digest.map { String(format: "%02x", $0) }.joined()
                do {
                    try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
                    accepted.append(contentsOf: group.map(\.id))
                } catch { /* Keep events pending for the next successful refresh. */ }
            }
        }
        return accepted
    }

    /// Credit and subscription alerts, one notification each. Returns the ids macOS accepted.
    func send(credit alerts: [CreditAlert]) async -> [String] {
        let status = await permission()
        guard status == .authorized || status == .provisional else { return [] }
        var accepted: [String] = []
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            content.threadIdentifier = "credits:" + alert.accountID
            content.userInfo = ["subscriptions": true]
            let digest = SHA256.hash(data: Data(("credit|" + alert.id).utf8))
            let identifier = digest.map { String(format: "%02x", $0) }.joined()
            do {
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
                accepted.append(alert.id)
            } catch { /* Sent again at the next check while it still applies. */ }
        }
        return accepted
    }

    func test() async -> Bool {
        let status = await permission(request: true)
        guard status == .authorized || status == .provisional else { return false }
        let content = UNMutableNotificationContent()
        content.title = "AI Usage Widget notifications are ready"
        content.body = "You’ll be notified below 10% remaining in a 5-hour window, after a confirmed usage reset, "
            + "and before credits are lost or a subscription charges."
        content.sound = .default
        do {
            try await center.add(UNNotificationRequest(identifier: "notification-test", content: content, trigger: nil))
            return true
        } catch { return false }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void) {
        let subscriptions = response.notification.request.content.userInfo["subscriptions"] as? Bool ?? false
        Task { @MainActor in if subscriptions, let open = self.onOpenSubscriptions { open() } else { self.onOpen?() } }
        completionHandler()
    }
}
