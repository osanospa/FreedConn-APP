import Foundation

enum RideReminderAuthorization: Equatable, Sendable {
    case notDetermined
    case denied
    case authorized
}

enum RideReminderTrigger: Equatable, Sendable {
    case userConfiguredTime
}

struct RideReminderConfiguration: Equatable, Sendable {
    let isEnabled: Bool
    let scheduledDate: Date?
    let configuredByUser: Bool
}

enum RideReminderRejection: Equatable, Sendable {
    case disabled
    case explicitUserConfigurationRequired
    case notificationPermissionMissing
    case scheduledDateMissing
    case scheduledDateInPast
}

enum RideReminderDecision: Equatable, Sendable {
    case schedule(at: Date)
    case doNotSchedule(RideReminderRejection)
}

enum RideReminderPolicy {
    static let supportedTrigger = RideReminderTrigger.userConfiguredTime

    static func decision(
        configuration: RideReminderConfiguration,
        authorization: RideReminderAuthorization,
        now: Date
    ) -> RideReminderDecision {
        guard configuration.isEnabled else { return .doNotSchedule(.disabled) }
        guard configuration.configuredByUser else { return .doNotSchedule(.explicitUserConfigurationRequired) }
        guard authorization == .authorized else { return .doNotSchedule(.notificationPermissionMissing) }
        guard let date = configuration.scheduledDate else { return .doNotSchedule(.scheduledDateMissing) }
        guard date > now else { return .doNotSchedule(.scheduledDateInPast) }
        return .schedule(at: date)
    }
}
