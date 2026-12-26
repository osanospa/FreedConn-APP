import XCTest
@testable import R1PlusApp

final class BluetoothBatteryTests: XCTestCase {
    func testBatteryServiceMatchingRequiresAdvertised180FOnSpecificDiscovery() {
        let compatible = BluetoothDiscoveryCandidate(
            token: UUID(),
            displayName: "Accesorio BLE",
            advertisedServiceUUIDs: ["180F", "180A"]
        )
        let nonmatching = BluetoothDiscoveryCandidate(
            token: UUID(),
            displayName: "R1-Plus",
            advertisedServiceUUIDs: ["180A"]
        )

        XCTAssertTrue(compatible.offersStandardBatteryService)
        XCTAssertFalse(nonmatching.offersStandardBatteryService)
        XCTAssertEqual(BluetoothBatteryPolicy.batteryServiceUUID, "180F")
        XCTAssertEqual(BluetoothBatteryPolicy.batteryLevelCharacteristicUUID, "2A19")
    }

    func testBatteryLevelAcceptsExactlyOneByteFromZeroThroughOneHundred() {
        XCTAssertEqual(BluetoothBatteryPolicy.parseBatteryLevel(Data([0])), 0)
        XCTAssertEqual(BluetoothBatteryPolicy.parseBatteryLevel(Data([100])), 100)
        XCTAssertNil(BluetoothBatteryPolicy.parseBatteryLevel(Data([101])))
        XCTAssertNil(BluetoothBatteryPolicy.parseBatteryLevel(Data()))
        XCTAssertNil(BluetoothBatteryPolicy.parseBatteryLevel(Data([50, 0])))
    }

    func testDiscoveredCandidateExpiresAndRequiresRediscovery() {
        let discoveredAt = Date(timeIntervalSince1970: 1_000)
        XCTAssertTrue(BluetoothBatteryPolicy.isCandidateCurrent(
            discoveredAt: discoveredAt,
            now: Date(timeIntervalSince1970: 1_029),
            lifetime: 30
        ))
        XCTAssertFalse(BluetoothBatteryPolicy.isCandidateCurrent(
            discoveredAt: discoveredAt,
            now: Date(timeIntervalSince1970: 1_031),
            lifetime: 30
        ))
    }

    func testCandidateGenerationDistinguishesRediscoveryOfSamePeripheral() {
        let token = UUID()
        let first = BluetoothDiscoveryCandidate(token: token, displayName: "Accesorio", advertisedServiceUUIDs: ["180F"])
        let rediscovered = BluetoothDiscoveryCandidate(token: token, displayName: "Accesorio", advertisedServiceUUIDs: ["180F"])
        let firstLease = BluetoothCandidateLease(candidate: first)
        let secondLease = BluetoothCandidateLease(candidate: rediscovered)

        XCTAssertEqual(first, rediscovered)
        XCTAssertNotEqual(firstLease, secondLease)
        XCTAssertFalse(firstLease.isCurrent(candidate: rediscovered, generation: secondLease.generation))
        XCTAssertTrue(secondLease.isCurrent(candidate: rediscovered, generation: secondLease.generation))
    }

    func testBatteryStatesTellTheTruthForCurrentClassicOnlyR1Plus() {
        XCTAssertEqual(BluetoothBatteryState.notAvailable.displayText(locale: Locale(identifier: "es")), "El porcentaje de batería no está disponible porque iOS no recibe un servicio de batería BLE compatible (180F/2A19).")
        XCTAssertEqual(BluetoothBatteryState.percentage(64).displayText(locale: Locale(identifier: "es")), "64 % · fuente: Battery Service 180F / Battery Level 2A19")
        XCTAssertEqual(BluetoothBatteryState.reading.displayText(locale: Locale(identifier: "es")), "Leyendo Battery Level 2A19…")
    }

    func testCandidateDisplayNeverContainsPeripheralIdentifier() {
        let identifier = UUID()
        let candidate = BluetoothDiscoveryCandidate(
            token: identifier,
            displayName: nil,
            advertisedServiceUUIDs: ["180F"]
        )

        XCTAssertFalse(candidate.safeDisplayName.contains(identifier.uuidString))
        XCTAssertEqual(candidate.safeDisplayName, L10n.text("Compatible BLE peripheral"))
    }

    func testProbeStateCoversCompatibleDiscoveryAndReadLifecycle() {
        let token = UUID()
        let candidate = BluetoothDiscoveryCandidate(token: token, displayName: "Accesorio", advertisedServiceUUIDs: ["180F"])
        let states: [BluetoothCapabilityProbe.State] = [
            .idle, .waitingForBluetooth, .scanning, .compatibleServiceFound(candidate),
            .readingBattery(candidate), .batteryPercentage(42), .failed(message: "error"), .cancelled
        ]

        XCTAssertEqual(states.count, 8)
    }
}
