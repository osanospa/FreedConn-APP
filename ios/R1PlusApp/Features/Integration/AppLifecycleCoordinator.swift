import SwiftUI

@MainActor
final class AppLifecycleCoordinator {
    typealias Cancellation = @MainActor () async -> Void

    private let cancelRefreshAndConnection: Cancellation
    private let cancelBluetoothProbe: Cancellation
    private let cancelDiagnostics: Cancellation
    private let cancelPreparation: Cancellation
    private let cancelPreview: Cancellation
    private let clearTransientCredential: Cancellation
    private var hasCancelledForCurrentBackgroundPeriod = false
    private(set) var isInBackground = false

    init(
        cancelRefreshAndConnection: @escaping Cancellation,
        cancelBluetoothProbe: @escaping Cancellation,
        cancelDiagnostics: @escaping Cancellation,
        cancelPreparation: @escaping Cancellation = {},
        cancelPreview: @escaping Cancellation,
        clearTransientCredential: @escaping Cancellation
    ) {
        self.cancelRefreshAndConnection = cancelRefreshAndConnection
        self.cancelBluetoothProbe = cancelBluetoothProbe
        self.cancelDiagnostics = cancelDiagnostics
        self.cancelPreparation = cancelPreparation
        self.cancelPreview = cancelPreview
        self.clearTransientCredential = clearTransientCredential
    }

    func scenePhaseChanged(_ phase: ScenePhase) async {
        switch phase {
        case .active:
            // Deliberately do not resume device work. Every contact remains user initiated.
            isInBackground = false
            hasCancelledForCurrentBackgroundPeriod = false
        case .inactive:
            // iOS may make the app inactive while presenting the system hotspot
            // confirmation. Keep the foreground join alive until the user answers.
            break
        case .background:
            isInBackground = true
            guard !hasCancelledForCurrentBackgroundPeriod else { return }
            hasCancelledForCurrentBackgroundPeriod = true
            await cancelRefreshAndConnection()
            await cancelBluetoothProbe()
            await cancelDiagnostics()
            await cancelPreparation()
            await cancelPreview()
            await clearTransientCredential()
        @unknown default:
            break
        }
    }
}
