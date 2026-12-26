import Foundation

struct SettingsState: Equatable, Sendable {
    let connectivityExplanation: String
    let internetContinuityExplanation: String
    let connectivityAssistLimitations: String
    let privacyExplanation: String
    let version: String
    let deviceStatus: String
    let deviceSettings: [SafeDeviceSetting]
    let deviceSettingsReadOnly: Bool
    let localStorageUsage: LocalStorageUsage

    var pendingSettingsCount: Int {
        deviceSettings.filter { $0.pendingValue != nil }.count
    }

    static let initial = SettingsState(
        connectivityExplanation: L10n.text("Wi-Fi carries camera control and live preview on the local network. Bluetooth-only camera control is not confirmed; the known Bluetooth profiles are audio profiles."),
        internetContinuityExplanation: L10n.text("R1-Plus Wi-Fi provides local camera access but no internet. To keep internet available, turn on Connectivity Assist in iPhone Settings > Wi-Fi. This app cannot change or verify that system setting."),
        connectivityAssistLimitations: L10n.text("Connectivity Assist may use cellular data and may be unavailable while roaming, in cellular Low Data Mode, or for some streaming apps."),
        privacyExplanation: L10n.text("A Wi-Fi password stays in memory while you use it. If you choose Save password, the app stores it only in this iPhone's protected Keychain. Local snapshots stay in this app unless you choose to share them."),
        version: "1.0",
        deviceStatus: L10n.text("Not checked"),
        deviceSettings: [],
        deviceSettingsReadOnly: true,
        localStorageUsage: .unavailable
    )
}

struct SanitizedReport {
    static let maximumDiagnosticCount = 8
    private static let knownProfiles = Set(["HFP", "A2DP", "AVRCP"])

    static func make(
        appName: String,
        appVersion: String,
        iOSVersion: String,
        connection: DeviceConnectionState,
        settingsPhase: DeviceSettingsPhase,
        pendingCount: Int,
        diagnostics: [DeviceDiagnostic],
        bluetoothProfileLabels: [String],
        batteryState: BluetoothBatteryState,
        storage: DeviceStorageVerification,
        locale: Locale = .current
    ) -> String {
        let connectionText: String = switch connection {
        case .connected: L10n.text("Connected", locale: locale)
        case .connecting, .retrying: L10n.text("Checking", locale: locale)
        case .disconnected: L10n.text("Not connected", locale: locale)
        case .failed: L10n.text("Unavailable", locale: locale)
        }
        let settingsText: String = switch settingsPhase {
        case .idle: L10n.text("Not checked", locale: locale)
        case .loading: L10n.text("Checking", locale: locale)
        case .loaded: L10n.text("Loaded", locale: locale)
        case .failed: L10n.text("Unavailable", locale: locale)
        }
        let batteryText: String = switch batteryState {
        case .percentage: L10n.text("Percentage available", locale: locale)
        case .compatibleServiceFound, .reading: L10n.text("Compatible service available", locale: locale)
        case .notAvailable, .failed, .cancelled: L10n.text("Unavailable", locale: locale)
        }
        let storageText: String = switch storage {
        case .unavailable:
            L10n.text("Unavailable", locale: locale)
        case let .accessible(fileCount, usedBytes):
            L10n.format(
                fileCount == 1 ? "%1$@ used · %2$d file" : "%1$@ used · %2$d files",
                AppStateMapper.storageUsedGB(usedBytes: usedBytes, locale: locale),
                Int(fileCount),
                locale: locale
            )
        }
        let profiles = bluetoothProfileLabels.filter { knownProfiles.contains($0) }
        let profileText = profiles.isEmpty ? L10n.text("Unavailable", locale: locale) : profiles.joined(separator: ", ")
        let allowedResults = Set([
            L10n.text("Reachable", locale: locale),
            L10n.text("Unavailable", locale: locale),
            L10n.text("Cancelled", locale: locale)
        ])
        let diagnosticLines = diagnostics.prefix(maximumDiagnosticCount).enumerated().map { index, diagnostic in
            let result = allowedResults.contains(diagnostic.result) ? diagnostic.result : L10n.text("Unavailable", locale: locale)
            return L10n.format("Local service %1$d: %2$@", index + 1, result, locale: locale)
        }

        var lines = [
            L10n.text("Sanitized R1-Plus report", locale: locale),
            "",
            L10n.format("App: %@", appName, locale: locale),
            L10n.format("Version: %@", appVersion, locale: locale),
            L10n.format("iOS: %@", iOSVersion, locale: locale),
            L10n.format("Connection: %@", connectionText, locale: locale),
            L10n.format("Settings: %1$@ · %2$d pending", settingsText, max(0, pendingCount), locale: locale),
            L10n.format("Known Bluetooth profiles: %@", profileText, locale: locale),
            L10n.format("R1-Plus battery: %@", batteryText, locale: locale),
            L10n.format("R1-Plus microSD: %@", storageText, locale: locale),
            L10n.text("Bounded local diagnostics:", locale: locale)
        ]
        lines.append(contentsOf: diagnosticLines.isEmpty ? [L10n.text("Not checked", locale: locale)] : diagnosticLines)
        lines.append("")
        lines.append(L10n.text("Limitations: Bluetooth audio profiles do not confirm camera control or battery access. The R1-Plus does not report total microSD capacity. This report contains no credentials, network addresses, identifiers, paths, raw device data, raw errors, or transcripts.", locale: locale))
        return lines.joined(separator: "\n")
    }
}

enum MoreSheet: Identifiable, Equatable {
    case sanitizedReport(String)
    case localStorage(LocalStorageUsage)

    var id: String {
        switch self {
        case .sanitizedReport: "sanitized-report"
        case .localStorage: "local-storage"
        }
    }
}
