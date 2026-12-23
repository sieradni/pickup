import Foundation
import UserNotifications

/// Tells someone their night was recorded without them opening the app. The
/// store takes this rather than the notification centre, so a check can see
/// what would have been said.
protocol SleepNotifier: AnyObject {
    func request() async -> Bool
    func allowed() async -> Bool
    func send(_ summary: MorningSummary) async
    /// Takes back a summary once the app is open and says the same thing.
    func clear()
}

/// What the morning notification says.
struct MorningSummary: Equatable, Sendable {
    var title: String
    var body: String

    init(_ session: SleepSession) {
        title = "You slept \(Fmt.duration(session.asleep))"
        var text = Fmt.span(session.bedtime, session.wake)
        if session.awake >= 10 * 60 { text += ", \(Fmt.duration(session.awake)) of it awake" }
        body = text + ". Open Pickup if that needs correcting."
    }
}

final class SystemNotifier: SleepNotifier {
    private static let identifier = "com.sieradni.pickup.summary"

    private var center: UNUserNotificationCenter { .current() }

    func request() async -> Bool {
        (try? await center.requestAuthorization(options: [.alert])) ?? false
    }

    func allowed() async -> Bool {
        await center.notificationSettings().authorizationStatus == .authorized
    }

    func send(_ summary: MorningSummary) async {
        let content = UNMutableNotificationContent()
        content.title = summary.title
        content.body = summary.body
        // It is worth reading at breakfast, not worth waking anyone for.
        content.interruptionLevel = .passive
        // One identifier: a new summary replaces the last one.
        try? await center.add(
            UNNotificationRequest(identifier: Self.identifier, content: content, trigger: nil)
        )
    }

    func clear() {
        center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
    }
}
