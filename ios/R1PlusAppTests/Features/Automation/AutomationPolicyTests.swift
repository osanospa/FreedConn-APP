import XCTest
@testable import R1PlusApp

final class AutomationPolicyTests: XCTestCase {
    func testPrepareCameraRequiresWiFiAndLocalNetworkPermission() {
        let deniedWiFi = AssistedCameraFlow.decide(
            action: .prepareCamera,
            readiness: .init(wifiConfiguration: .denied, localNetwork: .authorized, deviceReachable: false)
        )
        XCTAssertEqual(deniedWiFi, .failure(L10n.text("Wi-Fi access is unavailable. Open the app to review Wi-Fi permission and settings.")))

        let deniedLocal = AssistedCameraFlow.decide(
            action: .prepareCamera,
            readiness: .init(wifiConfiguration: .available, localNetwork: .denied, deviceReachable: false)
        )
        XCTAssertEqual(deniedLocal, .failure(L10n.text("Local Network access is off. Enable it in Settings before connecting to R1-Plus.")))
    }

    func testPrepareCameraIsAnAssistedForegroundFlow() {
        let decision = AssistedCameraFlow.decide(
            action: .prepareCamera,
            readiness: .init(wifiConfiguration: .available, localNetwork: .authorized, deviceReachable: false)
        )
        XCTAssertEqual(decision, .continueInForeground(L10n.text("Open R1-Plus to join camera Wi-Fi and check the device.")))
    }

    func testColdShortcutCanOpenForegroundPreparationBeforePermissionsAreKnown() {
        let decision = AssistedCameraFlow.decide(
            action: .prepareCamera,
            readiness: .init(wifiConfiguration: .unknown, localNetwork: .unknown, deviceReachable: false)
        )
        XCTAssertEqual(decision, .continueInForeground(L10n.text("Open R1-Plus to join camera Wi-Fi and check the device.")))
    }

    func testOpenLiveCameraUsesAssistedPreparationWhenDeviceIsNotReachable() {
        let decision = AssistedCameraFlow.decide(
            action: .openLiveCamera,
            readiness: .init(wifiConfiguration: .available, localNetwork: .authorized, deviceReachable: false)
        )
        XCTAssertEqual(decision, .continueInForeground(L10n.text("Open R1-Plus to connect first, then continue to the live camera.")))
    }

    func testAutomationCommandStoreConsumesEachActionOnce() async {
        let store = CameraAutomationCommandStore()
        await store.enqueue(.openLiveCamera)

        let first = await store.consume()
        let second = await store.consume()
        XCTAssertEqual(first, .openLiveCamera)
        XCTAssertNil(second)
    }

    func testOpenLiveCameraContinuesInForegroundWhenReady() {
        let decision = AssistedCameraFlow.decide(
            action: .openLiveCamera,
            readiness: .init(wifiConfiguration: .available, localNetwork: .authorized, deviceReachable: true)
        )
        XCTAssertEqual(decision, .continueInForeground(L10n.text("Open R1-Plus to view the live camera.")))
    }

    func testNoStartDeviceRecordingAutomationExistsForUnverifiedCommand() {
        XCTAssertEqual(CameraAutomationAction.allCases, [.prepareCamera, .openLiveCamera])
    }

    func testReminderSchedulesOnlyAfterExplicitAuthorizationAndConfiguration() {
        let date = Date(timeIntervalSince1970: 2_000)
        let configured = RideReminderConfiguration(isEnabled: true, scheduledDate: date, configuredByUser: true)
        XCTAssertEqual(
            RideReminderPolicy.decision(configuration: configured, authorization: .authorized, now: Date(timeIntervalSince1970: 1_000)),
            .schedule(at: date)
        )
        XCTAssertEqual(
            RideReminderPolicy.decision(configuration: configured, authorization: .denied, now: Date(timeIntervalSince1970: 1_000)),
            .doNotSchedule(.notificationPermissionMissing)
        )
    }

    func testReminderNeverTreatsBluetoothPowerAsATrigger() {
        let configuration = RideReminderConfiguration(isEnabled: true, scheduledDate: Date(timeIntervalSince1970: 2_000), configuredByUser: false)
        XCTAssertEqual(
            RideReminderPolicy.decision(configuration: configuration, authorization: .authorized, now: Date(timeIntervalSince1970: 1_000)),
            .doNotSchedule(.explicitUserConfigurationRequired)
        )
        XCTAssertEqual(RideReminderPolicy.supportedTrigger, .userConfiguredTime)
    }
}
