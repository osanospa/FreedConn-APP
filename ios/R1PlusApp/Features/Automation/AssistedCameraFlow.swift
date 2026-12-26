import Foundation

enum CameraAutomationAction: CaseIterable, Equatable, Sendable {
    case prepareCamera
    case openLiveCamera
}

enum AutomationPermission: Equatable, Sendable {
    case unknown
    case available
    case authorized
    case denied
}

struct CameraAutomationReadiness: Equatable, Sendable {
    let wifiConfiguration: AutomationPermission
    let localNetwork: AutomationPermission
    let deviceReachable: Bool
}

enum AssistedCameraDecision: Equatable, Sendable {
    case continueInForeground(String)
    case failure(String)
}

actor CameraAutomationCommandStore {
    static let shared = CameraAutomationCommandStore()
    static let commandEnqueued = Notification.Name("CameraAutomationCommandEnqueued")

    private var pending: CameraAutomationAction?

    func enqueue(_ action: CameraAutomationAction) {
        pending = action
        NotificationCenter.default.post(name: Self.commandEnqueued, object: nil)
    }

    func consume() -> CameraAutomationAction? {
        defer { pending = nil }
        return pending
    }
}

enum AssistedCameraFlow {
    static func decide(action: CameraAutomationAction, readiness: CameraAutomationReadiness) -> AssistedCameraDecision {
        guard readiness.wifiConfiguration != .denied else {
            return .failure(L10n.text("Wi-Fi access is unavailable. Open the app to review Wi-Fi permission and settings."))
        }
        guard readiness.localNetwork != .denied else {
            return .failure(L10n.text("Local Network access is off. Enable it in Settings before connecting to R1-Plus."))
        }

        switch action {
        case .prepareCamera:
            return .continueInForeground(L10n.text("Open R1-Plus to join camera Wi-Fi and check the device."))
        case .openLiveCamera:
            return readiness.deviceReachable
                ? .continueInForeground(L10n.text("Open R1-Plus to view the live camera."))
                : .continueInForeground(L10n.text("Open R1-Plus to connect first, then continue to the live camera."))
        }
    }
}

actor AutomationReadinessStore {
    static let shared = AutomationReadinessStore()

    private var readiness = CameraAutomationReadiness(
        wifiConfiguration: .unknown,
        localNetwork: .unknown,
        deviceReachable: false
    )

    func update(_ readiness: CameraAutomationReadiness) { self.readiness = readiness }
    func current() -> CameraAutomationReadiness { readiness }
}
