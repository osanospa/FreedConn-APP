import XCTest
#if canImport(R1PlusApp)
@testable import R1PlusApp
#endif

final class DeviceUIStateTests: XCTestCase {
    func testInitialStateIsOfflineReadOnlyAndHasNoFakeDiagnostics() {
        let state = DeviceUIState.initial
        XCTAssertEqual(state.connection, .offline)
        XCTAssertTrue(state.settings.isEmpty)
        XCTAssertTrue(state.diagnostics.isEmpty)
        XCTAssertEqual(state.bluetooth.probeState, .notStarted)
    }

    func testStatusPresentationNeverInventsRTSPVerification() throws {
        let source = try String(contentsOf: appSource("Features/DeviceUI/DeviceView.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains("private var rtspStatus: String"))
        XCTAssertTrue(source.contains("diagnostic.name.uppercased().contains(\"RTSP\")"))
        XCTAssertTrue(source.contains("return L10n.text(\"Not checked\")"))
    }

    func testMappedSettingsPreserveMenuVerifiedEditability() {
        let state = AppStateMapper.device(
            connection: .connected(status: "ready"),
            settingsPhase: .loaded,
            settings: [SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"])],
            pendingConfirmation: nil,
            transactionMessage: nil,
            bluetooth: .initial,
            diagnostics: []
        )
        XCTAssertEqual(state.connection, .connected)
        XCTAssertTrue(state.settings[0].isEditable)
        XCTAssertEqual(state.settings[0].options, ["1080P", "720P"])
    }

    func testOptionlessMappedSettingIsReadOnly() {
        let state = AppStateMapper.device(
            connection: .connected(status: "ready"),
            settingsPhase: .loaded,
            settings: [SafeDeviceSetting(parameterID: 5, title: "Recording audio", value: "ON", options: [])],
            pendingConfirmation: nil,
            transactionMessage: nil,
            bluetooth: .initial,
            diagnostics: []
        )
        XCTAssertFalse(state.settings[0].isEditable)
        XCTAssertEqual(state.settings[0].detail, "Current value from R1-Plus · Read only")
    }

    func testDiagnosticsAreBounded() {
        let oversized = (0..<25).map { DeviceDiagnostic(name: "Check \($0)", result: "Ready") }
        let state = DeviceUIState(connection: .connected, settingsPhase: .loaded, settings: [], pendingConfirmation: nil, transactionMessage: nil, bluetooth: .initial, diagnostics: oversized)
        XCTAssertEqual(state.diagnostics.count, DeviceUIState.diagnosticLimit)
    }

    func testAccessibilityValuesDescribeConnectionBluetoothAndDiagnosticResults() {
        XCTAssertEqual(DeviceUIConnection.connected.accessibilityValue, "Connected to R1-Plus")
        XCTAssertEqual(BluetoothProbeUIState.scanning.accessibilityValue, "Scanning for app-accessible Bluetooth services")
        XCTAssertEqual(DeviceDiagnostic(name: "RTSP", result: "Reachable").accessibilityValue, "RTSP: Reachable")
    }

    func testSettingsGroupInPolicyOrderAndVersionIsReadOnly() {
        let state = DeviceUIState(
            connection: .connected,
            settingsPhase: .loaded,
            settings: [
                SafeDeviceSetting(parameterID: 0x209, title: "Version", value: "20190722 18:36", options: []),
                SafeDeviceSetting(parameterID: 0x108, title: "White balance", value: "Auto", options: ["Auto", "Cloudy"]),
                SafeDeviceSetting(parameterID: 0x000, title: "Video resolution", value: "1080P", options: ["1080P", "720P"])
            ],
            pendingConfirmation: nil,
            transactionMessage: nil,
            bluetooth: .initial,
            diagnostics: []
        )

        XCTAssertEqual(state.settingGroups.map(\.category), [.record, .capture, .system])
        XCTAssertEqual(state.settingGroups.flatMap(\.settings).map(\.parameterID), [0x000, 0x108, 0x209])
        XCTAssertFalse(state.settingGroups.last?.settings.first?.isEditable == true)
    }

    func testPendingStoreAcceptsNewCaptureSettingAndRejectsReadOnlyVersion() async throws {
        let fixture = try makeStoreFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        try await store.replaceValidatedCatalog(with: [
            SafeDeviceSetting(parameterID: 0x108, title: "White balance", value: "Auto", options: ["Auto", "Cloudy"]),
            SafeDeviceSetting(parameterID: 0x209, title: "Version", value: "20190722 18:36", options: ["20190722 18:36"])
        ])
        try await store.select(id: 0x108, value: "Cloudy")

        let loaded = try await store.load()
        XCTAssertEqual(loaded.catalog.map(\.parameterID), [0x108])
        XCTAssertEqual(loaded.pending, [PendingSettingIntent(parameterID: 0x108, value: "Cloudy")])
        do {
            try await store.select(id: 0x209, value: "20190722 18:36")
            XCTFail("Version must remain read-only")
        } catch let error as PendingSettingStoreError {
            XCTAssertEqual(error, .settingUnavailable)
        }
    }

    func testPendingStorePersistsAndReloadsValidatedCatalogAndReplacementSelection() async throws {
        let fixture = try makeStoreFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        let catalog = [
            SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"]),
            SafeDeviceSetting(parameterID: 4, title: "Wide dynamic range", value: "ON", options: ["ON", "OFF"])
        ]

        try await store.replaceValidatedCatalog(with: catalog)
        try await store.select(id: 0, value: "720P")
        try await store.select(id: 0, value: "1080P")
        try await store.select(id: 0, value: "720P")
        try await store.select(id: 4, value: "OFF")

        let reloaded = try await PendingSettingStore(fileURL: fixture.fileURL).load()
        XCTAssertEqual(reloaded.catalog.map(\.parameterID), [0, 4])
        XCTAssertEqual(reloaded.catalog[0].options, ["1080P", "720P"])
        XCTAssertEqual(reloaded.pending, [
            PendingSettingIntent(parameterID: 0, value: "720P"),
            PendingSettingIntent(parameterID: 4, value: "OFF")
        ])
    }

    func testPendingStoreUsesAtomicReplacementWithoutLeavingPartialFiles() async throws {
        let fixture = try makeStoreFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        try await store.replaceValidatedCatalog(with: [
            SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"])
        ])
        try await store.select(id: 0, value: "720P")
        try await store.select(id: 0, value: "1080P")

        let files = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
        XCTAssertEqual(files, [fixture.fileURL.lastPathComponent])
        XCTAssertTrue(try JSONDecoder().decode(PendingSettingDocument.self, from: Data(contentsOf: fixture.fileURL)).pending.isEmpty)
    }

    func testPendingStoreRejectsUnknownDestructiveWiFiReadOnlyEmptyAndFreeFormValues() async throws {
        let fixture = try makeStoreFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        try await store.replaceValidatedCatalog(with: [
            SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"]),
            SafeDeviceSetting(parameterID: 5, title: "Recording audio", value: "ON", options: []),
            SafeDeviceSetting(parameterID: 0x206, title: "Clear buffer", value: "safe", options: ["erase"]),
            SafeDeviceSetting(parameterID: 0x300, title: "Wi-Fi name", value: "old", options: ["new"]),
            SafeDeviceSetting(parameterID: 0x301, title: "Wi-Fi password", value: "old", options: ["new"]),
            SafeDeviceSetting(parameterID: 0x999, title: "Unknown", value: "old", options: ["new"])
        ])

        let loaded = try await store.load()
        XCTAssertEqual(loaded.catalog.map(\.parameterID), [0])
        for (id, value) in [(UInt32(5), "OFF"), (0x206, "erase"), (0x300, "new"), (0x301, "new"), (0x999, "new"), (0, "free form"), (0, "")] {
            do {
                try await store.select(id: id, value: value)
                XCTFail("Expected selection rejection for \(id)")
            } catch let error as PendingSettingStoreError {
                XCTAssertTrue(error == .settingUnavailable || error == .optionUnavailable)
            }
        }
        let pending = try await store.load().pending
        XCTAssertTrue(pending.isEmpty)
    }

    func testCachedCatalogBuildsOfflineWritableSettingsWithQueuedValueAndOutcome() {
        let document = PendingSettingDocument(
            pending: [PendingSettingIntent(parameterID: 0, value: "720P")],
            catalog: [PendingSettingCatalogEntry(parameterID: 0, title: "Video resolution", currentValue: "1080P", options: ["1080P", "720P"])]
        )
        let settings = document.offlineSettings(outcomes: [0: .queued])

        XCTAssertEqual(settings.count, 1)
        XCTAssertEqual(settings[0].value, "1080P")
        XCTAssertEqual(settings[0].pendingValue, "720P")
        XCTAssertEqual(settings[0].pendingOutcome, .queued)
        XCTAssertEqual(settings[0].options, ["1080P", "720P"])
    }

    private func appSource(_ path: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("R1PlusApp")
            .appendingPathComponent(path)
    }

    private func makeStoreFixture() throws -> (directory: URL, fileURL: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PendingSettingStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return (directory, directory.appendingPathComponent("pending-settings.json"))
    }
}
