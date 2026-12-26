import Foundation

enum AppStateMapper {
    static func ride(
        connection: DeviceConnectionState,
        settings: [SafeDeviceSetting],
        preview: LivePreviewState,
        capability: LivePreviewCapability = .production,
        preRideCheck: PreRideCheckState = .idle,
        storage: DeviceStorageVerification = .unavailable,
        cardCapacityGB: Int = CardCapacityStore.defaultGB,
        storageIsCurrent: Bool = true
    ) -> RideConsoleState {
        let connected: Bool
        let status: String
        switch connection {
        case .disconnected:
            connected = false; status = L10n.text("Not connected")
        case .connecting:
            connected = false; status = L10n.text("Connecting")
        case .retrying:
            connected = false; status = L10n.text("Retrying")
        case .connected:
            connected = true; status = L10n.text("Connected")
        case .failed:
            connected = false; status = L10n.text("Connection unavailable")
        }

        let camera: CameraHeroState
        if !connected {
            camera = RideConsoleState.initial.camera
        } else if !capability.permitsPreview {
            camera = CameraHeroState(
                presentation: .unavailable,
                title: L10n.text("Live preview unavailable"),
                detail: capability.unavailableReason,
                captureDescription: L10n.text("Local snapshot and recording controls stay disabled."),
                canCaptureLocally: false
            )
        } else {
            switch preview {
            case .idle, .stopped:
                camera = CameraHeroState(presentation: .stopped, title: L10n.text("Preview stopped"), detail: L10n.text("Start preview when you are ready."), captureDescription: L10n.text("No local snapshot is available until a frame arrives."), canCaptureLocally: false)
            case .starting:
                camera = CameraHeroState(presentation: .connecting, title: L10n.text("Starting preview"), detail: L10n.text("Waiting for a decoded frame."), captureDescription: L10n.text("Local snapshots remain disabled."), canCaptureLocally: false)
            case let .live(jpegData, width, height):
                camera = CameraHeroState(
                    presentation: .live,
                    title: L10n.text("Live preview"),
                    detail: "\(width)×\(height) · RTSP/RTP MJPEG",
                    captureDescription: L10n.text("A live frame is available."),
                    canCaptureLocally: true,
                    frameJPEG: jpegData
                )
            case let .unavailable(reason):
                camera = CameraHeroState(presentation: .unavailable, title: L10n.text("Live preview unavailable"), detail: reason, captureDescription: L10n.text("Local snapshots remain disabled."), canCaptureLocally: false)
            }
        }

        let resolutionSetting = settings.first { $0.parameterID == 0x000 }
        let wdrSetting = settings.first { $0.parameterID == 0x004 }
        let audioSetting = settings.first { $0.parameterID == 0x005 }
        let resolution = resolutionSetting.flatMap { $0.readFailed ? nil : $0.value }
        let WDR = wdrSetting.flatMap { $0.readFailed ? nil : $0.value }
        let audio = audioSetting.flatMap { $0.readFailed ? nil : $0.value }
        // Values from Menu.xml are exact device bytes and are intentionally not translated.
        let modeValues = [resolution, WDR.map { "WDR \($0)" }].compactMap { $0 }
        let modeChecked = !modeValues.isEmpty
        let audioChecked = audio != nil
        let modeReadFailed = connected && (resolutionSetting?.readFailed == true || wdrSetting?.readFailed == true)
        let audioReadFailed = connected && audioSetting?.readFailed == true
        let readError = L10n.text("Read error")
        let notChecked = L10n.text("Not checked")
        let storageDetail: String
        let storageChecked: Bool
        var storageReady = false
        switch storage {
        case .unavailable:
            storageDetail = notChecked
            storageChecked = false
        case let .accessible(_, usedBytes):
            storageDetail = Self.storageDetail(usedBytes: usedBytes, locale: Locale.current, cardCapacityGB: cardCapacityGB)
            storageChecked = true
            let total = max(UInt64(1), CardCapacityOption.bytes(forGB: cardCapacityGB))
            storageReady = storageIsCurrent && Double(usedBytes) / Double(total) < 0.95
        }

        return RideConsoleState(
            deviceName: "R1-Plus",
            deviceStatus: status,
            camera: camera,
            readiness: ReadinessSummary(items: [
                .init(kind: .cameraLink, title: L10n.text("Camera"), detail: connected ? "GPSOCKET" : notChecked, isReady: connected),
                .init(kind: .deviceMode, title: L10n.text("Mode"), detail: modeChecked ? modeValues.joined(separator: " · ") : (modeReadFailed ? readError : notChecked), isReady: modeChecked),
                .init(kind: .storage, title: L10n.text("microSD"), detail: storageDetail, isReady: storageReady),
                .init(kind: .audio, title: L10n.text("Audio"), detail: audio ?? (audioReadFailed ? readError : notChecked), isReady: audioChecked)
            ]),
            prepareReminder: .truthful,
            preRideCheck: preRideCheck
        )
    }

    static func storageUsedGB(usedBytes: UInt64, locale: Locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        let gigabytes = Double(usedBytes) / 1_000_000_000
        return "\(formatter.string(from: NSNumber(value: gigabytes)) ?? String(format: "%.2f", gigabytes)) GB"
    }

    static func storageDetail(fileCount: UInt16, usedBytes: UInt64, locale: Locale, cardCapacityGB: Int = CardCapacityStore.defaultGB) -> String {
        storageDetail(usedBytes: usedBytes, locale: locale, cardCapacityGB: cardCapacityGB)
    }

    static func storageDetail(usedBytes: UInt64, locale: Locale, cardCapacityGB: Int = CardCapacityStore.defaultGB) -> String {
        let used = storageUsedGB(usedBytes: usedBytes, locale: locale)
        return "\(used) / \(CardCapacityOption.label(forGB: cardCapacityGB))"
    }

    static func device(
        connection: DeviceConnectionState,
        settingsPhase: DeviceSettingsPhase,
        settings: [SafeDeviceSetting],
        pendingConfirmation: SettingConfirmationPresentation?,
        transactionMessage: String?,
        bluetooth: BluetoothEvidence,
        diagnostics: [DeviceDiagnostic]
    ) -> DeviceUIState {
        let mapped: DeviceUIConnection = switch connection {
        case .connected: .connected
        case .connecting, .retrying: .connecting
        case .disconnected: .offline
        case .failed: .failed
        }
        return DeviceUIState(
            connection: mapped,
            settingsPhase: settingsPhase,
            settings: settings,
            pendingConfirmation: pendingConfirmation,
            transactionMessage: transactionMessage,
            bluetooth: bluetooth,
            diagnostics: diagnostics
        )
    }

    static func settings(connection: DeviceConnectionState, settings: [SafeDeviceSetting], localStorageUsage: LocalStorageUsage = .unavailable) -> SettingsState {
        let status: String = switch connection {
        case .disconnected: L10n.text("Not checked")
        case .connecting: L10n.text("Checking")
        case .retrying: L10n.text("Retrying")
        case .connected: L10n.text("Connected · values read from R1-Plus")
        case .failed: L10n.text("Unavailable")
        }
        return SettingsState(
            connectivityExplanation: SettingsState.initial.connectivityExplanation,
            internetContinuityExplanation: SettingsState.initial.internetContinuityExplanation,
            connectivityAssistLimitations: SettingsState.initial.connectivityAssistLimitations,
            privacyExplanation: SettingsState.initial.privacyExplanation,
            version: SettingsState.initial.version,
            deviceStatus: status,
            deviceSettings: settings,
            deviceSettingsReadOnly: !settings.contains(where: \.isEditable),
            localStorageUsage: localStorageUsage
        )
    }

    private static func value(id: String, in settings: [SafeDeviceSetting]) -> String? {
        settings.first(where: { $0.id == id })?.value
    }
}
