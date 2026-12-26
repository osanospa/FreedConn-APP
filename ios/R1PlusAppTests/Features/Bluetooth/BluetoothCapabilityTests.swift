import XCTest
@testable import R1PlusApp

final class BluetoothCapabilityTests: XCTestCase {
    func testDiscoveredCoreBluetoothServicesAreAppAccessibleEvidence() {
        let evidence = BluetoothCapabilityEvidence.discovered(
            name: "R1-Plus BLE",
            serviceUUIDs: ["FFF0", "180A"]
        )

        XCTAssertEqual(evidence.deviceName, "R1-Plus BLE")
        XCTAssertEqual(evidence.serviceUUIDs, ["180A", "FFF0"])
        XCTAssertEqual(evidence.classification, .appAccessibleServiceAdvertisement)
        XCTAssertFalse(evidence.provesCameraControl)
    }

    func testClassicAudioProfilesAreKnowledgeNotCameraControlEvidence() {
        for profile in ClassicBluetoothProfile.allCases {
            let evidence = BluetoothCapabilityEvidence.classicAudioProfile(profile)
            XCTAssertEqual(evidence.classification, .classicAudioProfileKnowledge)
            XCTAssertTrue(evidence.serviceUUIDs.isEmpty)
            XCTAssertFalse(evidence.provesCameraControl)
            XCTAssertTrue(evidence.explanation.contains("does not prove camera control"))
        }
    }

    func testProbePolicyRequiresUserStartAndBoundsScan() {
        XCTAssertEqual(BluetoothProbePolicy(userInitiated: false, timeout: .seconds(5)).validation, .rejectedUserStartRequired)
        XCTAssertEqual(BluetoothProbePolicy(userInitiated: true, timeout: .zero).validation, .rejectedInvalidTimeout)
        XCTAssertEqual(BluetoothProbePolicy(userInitiated: true, timeout: .seconds(5)).validation, .allowed)
    }
}
