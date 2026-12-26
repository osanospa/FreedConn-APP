import Foundation
import UserNotifications

@MainActor
final class RideReminderScheduler {
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound])
    }

    func schedule(
        configuration: RideReminderConfiguration,
        now: Date = Date()
    ) async throws -> RideReminderDecision {
        let settings = await center.notificationSettings()
        let authorization: RideReminderAuthorization = switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: .authorized
        case .denied: .denied
        case .notDetermined: .notDetermined
        @unknown default: .notDetermined
        }
        let decision = RideReminderPolicy.decision(
            configuration: configuration,
            authorization: authorization,
            now: now
        )
        guard case let .schedule(date) = decision else { return decision }

        let content = UNMutableNotificationContent()
        content.title = String(localized: "Prepare your R1-Plus camera")
        content.body = String(localized: "Open the app to join camera Wi-Fi and confirm the device is ready before your ride.")
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: date.timeIntervalSince(now), repeats: false)
        try await center.add(UNNotificationRequest(identifier: "ride-reminder", content: content, trigger: trigger))
        return decision
    }
}
