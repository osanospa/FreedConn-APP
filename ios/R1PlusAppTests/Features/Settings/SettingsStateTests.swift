import XCTest
#if canImport(R1PlusApp)
@testable import R1PlusApp
#endif

final class SettingsStateTests: XCTestCase {
    func testConnectivityExplanationNamesBothTransportLimits() {
        let state = SettingsState.initial
        XCTAssertTrue(state.connectivityExplanation.localizedCaseInsensitiveContains("bluetooth"))
        XCTAssertTrue(state.connectivityExplanation.localizedCaseInsensitiveContains("wi-fi"))
        XCTAssertTrue(state.connectivityExplanation.localizedCaseInsensitiveContains("not confirmed"))
    }

    func testInternetContinuityGuidanceIsTruthfulAndNamesSystemBoundary() {
        let state = SettingsState.initial
        XCTAssertTrue(state.internetContinuityExplanation.localizedCaseInsensitiveContains("no internet"))
        XCTAssertTrue(state.internetContinuityExplanation.localizedCaseInsensitiveContains("connectivity assist"))
        XCTAssertTrue(state.internetContinuityExplanation.localizedCaseInsensitiveContains("cannot change"))
        XCTAssertTrue(state.internetContinuityExplanation.localizedCaseInsensitiveContains("cannot change or verify"))
        XCTAssertTrue(state.connectivityAssistLimitations.localizedCaseInsensitiveContains("cellular data"))
        XCTAssertTrue(state.connectivityAssistLimitations.localizedCaseInsensitiveContains("roaming"))
        XCTAssertTrue(state.connectivityAssistLimitations.localizedCaseInsensitiveContains("low data mode"))
        XCTAssertTrue(state.connectivityAssistLimitations.localizedCaseInsensitiveContains("streaming apps"))
    }

    func testInitialSettingsAreReadOnlyAndNotChecked() {
        let state = SettingsState.initial
        XCTAssertTrue(state.deviceSettings.isEmpty)
        XCTAssertTrue(state.deviceSettingsReadOnly)
        XCTAssertEqual(state.deviceStatus, "Not checked")
        XCTAssertEqual(state.pendingSettingsCount, 0)
        XCTAssertEqual(state.localStorageUsage, .unavailable)
    }

    func testPendingCountIncludesOnlyQueuedSelections() {
        let mapped = AppStateMapper.settings(
            connection: .disconnected,
            settings: [
                SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"], pendingValue: "720P"),
                SafeDeviceSetting(parameterID: 4, title: "Wide dynamic range", value: "ON", options: ["ON", "OFF"])
            ],
            localStorageUsage: .available(fileCount: 2, totalBytes: 1_048_576)
        )
        XCTAssertEqual(mapped.pendingSettingsCount, 1)
        XCTAssertEqual(mapped.localStorageUsage, .available(fileCount: 2, totalBytes: 1_048_576))
    }

    func testSanitizedReportIncludesOnlyBoundedCategoriesAndExcludesForbiddenSamples() {
        let forbidden = [
            "top-secret", "Freedconn", "192.168.25.1", "8081", "AA:BB:CC:DD:EE:FF",
            "device-identifier-123", "/private/var/mobile/media", "raw-device-bytes",
            "socket timed out at 192.168.25.1", "full transcript text"
        ]
        let report = SanitizedReport.make(
            appName: "R1-Plus Ride Console",
            appVersion: "1.2",
            iOSVersion: "27.3",
            connection: .connected(status: forbidden[7]),
            settingsPhase: .failed(forbidden[8]),
            pendingCount: 3,
            diagnostics: (0..<12).map { index in
                DeviceDiagnostic(name: index == 0 ? forbidden[2] : "known-\(index)", result: index == 1 ? forbidden[8] : L10n.text("Reachable"))
            },
            bluetoothProfileLabels: ["HFP", "A2DP", "AVRCP", forbidden[4]],
            batteryState: .failed(forbidden[8]),
            storage: .accessible(fileCount: 2, usedBytes: 23_996 * 1_024),
            locale: Locale(identifier: "en")
        )

        XCTAssertTrue(report.contains("R1-Plus Ride Console"))
        XCTAssertTrue(report.contains("1.2"))
        XCTAssertTrue(report.contains("27.3"))
        XCTAssertTrue(report.contains("Connected"))
        XCTAssertTrue(report.contains("3"))
        XCTAssertTrue(report.contains("HFP"))
        XCTAssertTrue(report.contains("2 files"))
        XCTAssertLessThanOrEqual(report.components(separatedBy: "Local service ").count - 1, SanitizedReport.maximumDiagnosticCount)
        for sample in forbidden {
            XCTAssertFalse(report.localizedCaseInsensitiveContains(sample), "Report leaked forbidden sample: \(sample)")
        }
    }
}
