import AppIntents

@available(iOS 17.0, *)
struct PrepareMyCameraIntent: AppIntent {
    static let title: LocalizedStringResource = "Prepare My Camera"
    static let description = IntentDescription("Opens R1-Plus for an assisted foreground Wi-Fi and camera readiness check.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let readiness = await AutomationReadinessStore.shared.current()
        switch AssistedCameraFlow.decide(action: .prepareCamera, readiness: readiness) {
        case let .continueInForeground(message):
            await CameraAutomationCommandStore.shared.enqueue(.prepareCamera)
            return .result(dialog: IntentDialog(stringLiteral: message))
        case let .failure(message):
            throw AssistedCameraIntentError(message)
        }
    }
}

@available(iOS 17.0, *)
struct OpenLiveCameraIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Live Camera"
    static let description = IntentDescription("Opens the live camera in R1-Plus when the local device is reachable.")
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let readiness = await AutomationReadinessStore.shared.current()
        switch AssistedCameraFlow.decide(action: .openLiveCamera, readiness: readiness) {
        case let .continueInForeground(message):
            await CameraAutomationCommandStore.shared.enqueue(.openLiveCamera)
            return .result(dialog: IntentDialog(stringLiteral: message))
        case let .failure(message):
            throw AssistedCameraIntentError(message)
        }
    }
}

private struct AssistedCameraIntentError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@available(iOS 17.0, *)
struct R1PlusAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PrepareMyCameraIntent(),
            phrases: ["Prepare my camera in \(.applicationName)"],
            shortTitle: "Prepare My Camera",
            systemImageName: "wifi"
        )
        AppShortcut(
            intent: OpenLiveCameraIntent(),
            phrases: ["Open live camera in \(.applicationName)"],
            shortTitle: "Open Live Camera",
            systemImageName: "video"
        )
        AppShortcut(
            intent: PlayMusicIntent(),
            phrases: ["Play music in \(.applicationName)", "Reproducir música en \(.applicationName)"],
            shortTitle: "Play Music",
            systemImageName: "play.fill"
        )
        AppShortcut(
            intent: PauseMusicIntent(),
            phrases: ["Pause music in \(.applicationName)", "Pausar música en \(.applicationName)"],
            shortTitle: "Pause Music",
            systemImageName: "pause.fill"
        )
        AppShortcut(
            intent: NextMusicIntent(),
            phrases: ["Next track in \(.applicationName)", "Siguiente canción en \(.applicationName)"],
            shortTitle: "Next Track",
            systemImageName: "forward.fill"
        )
    }
}
