import XCTest
@testable import R1PlusApp

final class SettingTransactionTests: XCTestCase {
    private let menu = [
        DeviceSetting(id: 0, name: "Resolution", allowedValues: ["720P", "1080P"]),
        DeviceSetting(id: SettingPolicy.wifiPasswordID, name: "Wi-Fi password", allowedValues: [])
    ]

    func testConfirmationIsBoundToIDOldAndNewValues() async throws {
        let expandedMenu = menu + [DeviceSetting(id: 4, name: "Wide dynamic range", allowedValues: ["OFF", "ON"])]
        let client = ScriptedClient([
            .read(0, Data(text: "720P")),
            .read(0, Data(text: "720P")),
            .read(4, Data(text: "OFF"))
        ])
        let transactions = SettingTransactionService(client: client, tokenKey: Data(text: "test-key"))
        let confirmation = try await transactions.prepare(id: 0, newValue: "1080P", menu: expandedMenu)
        do {
            _ = try await transactions.apply(id: 0, newValue: "720P", confirmation: confirmation, menu: expandedMenu)
            XCTFail("Expected new-value confirmation mismatch")
        } catch let error as SettingTransactionError {
            XCTAssertEqual(error, .confirmationMismatch)
        }
        do {
            _ = try await transactions.apply(id: 4, newValue: "ON", confirmation: confirmation, menu: expandedMenu)
            XCTFail("Expected ID confirmation mismatch")
        } catch let error as SettingTransactionError {
            XCTAssertEqual(error, .confirmationMismatch)
        }
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls, ["read:0", "read:0", "read:4"])
        XCTAssertFalse(calls.contains(where: { $0.hasPrefix("write:") }))
    }

    func testRejectsForbiddenIDUnknownOptionAndOptionlessSettingWithoutIO() async {
        let client = ScriptedClient([])
        let transactions = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let optionless = menu + [DeviceSetting(id: 0x204, name: "Beep", allowedValues: [])]
        for (id, value, candidateMenu) in [
            (UInt32(0x207), "x", menu),
            (UInt32(0), "4K", menu),
            (UInt32(0x204), "on", optionless),
            (SettingPolicy.wifiNameID, "unsafe", [DeviceSetting(id: SettingPolicy.wifiNameID, name: "Wi-Fi name", allowedValues: ["unsafe"])]),
            (SettingPolicy.wifiPasswordID, "unsafe", [DeviceSetting(id: SettingPolicy.wifiPasswordID, name: "Wi-Fi password", allowedValues: ["unsafe"])])
        ] {
            do {
                _ = try await transactions.prepare(id: id, newValue: value, menu: candidateMenu)
                XCTFail("Expected rejection for \(id)")
            } catch { }
        }
        let calls = await client.recordedCalls()
        XCTAssertTrue(calls.isEmpty)
    }

    func testRealMenuOptionWritesWireIDAndRollsBackOldWireID() async throws {
        let realMenu = [DeviceSetting(
            id: 0x108,
            name: "White Balance",
            options: [
                DeviceSettingOption(name: "Auto", wireValue: Data([0x00])),
                DeviceSettingOption(name: "Cloudy", wireValue: Data([0x02]))
            ]
        )]
        let client = ScriptedClient([
            .read(0x108, Data([0x00])), .read(0x108, Data([0x00])),
            .write(0x108, Data([0x02])), .read(0x108, Data([0x7f])),
            .write(0x108, Data([0x00])), .read(0x108, Data([0x00]))
        ])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0x108, newValue: "Cloudy", menu: realMenu)
        XCTAssertEqual(confirmation.oldValue, "Auto")
        XCTAssertEqual(confirmation.newValue, "Cloudy")

        do {
            _ = try await service.apply(id: 0x108, newValue: "Cloudy", confirmation: confirmation, menu: realMenu)
            XCTFail("Expected rollback report")
        } catch let error as SettingTransactionError {
            XCTAssertEqual(error, .verificationFailedRollbackSucceeded)
        }
        let writes = await client.recordedWriteValues()
        XCTAssertEqual(writes, [Data([0x02]), Data([0x00])])
    }

    func testSuccessfulWriteIsVerified() async throws {
        let client = ScriptedClient([
            .read(0, Data(text: "720P")), .read(0, Data(text: "720P")),
            .write(0, Data(text: "1080P")), .read(0, Data(text: "1080P"))
        ])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)
        let result = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu)
        XCTAssertEqual(result.verifiedValue, "1080P")
        let remaining = await client.remaining()
        XCTAssertEqual(remaining, 0)
    }

    func testMismatchedReadbackRollsBackAndVerifies() async throws {
        let client = ScriptedClient([
            .read(0, Data(text: "720P")), .read(0, Data(text: "720P")),
            .write(0, Data(text: "1080P")), .read(0, Data(text: "corrupt")),
            .write(0, Data(text: "720P")), .read(0, Data(text: "720P"))
        ])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)
        do {
            _ = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu)
            XCTFail("Expected rollback report")
        } catch let error as SettingTransactionError {
            XCTAssertEqual(error, .verificationFailedRollbackSucceeded)
        }
        let remaining = await client.remaining()
        XCTAssertEqual(remaining, 0)
    }

    func testReadbackFailureRollsBack() async throws {
        let client = ScriptedClient([
            .read(0, Data(text: "720P")), .read(0, Data(text: "720P")),
            .write(0, Data(text: "1080P")), .readFailure(0),
            .write(0, Data(text: "720P")), .read(0, Data(text: "720P"))
        ])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)
        do { _ = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu) }
        catch let error as SettingTransactionError { XCTAssertEqual(error, .verificationFailedRollbackSucceeded) }
        let remaining = await client.remaining()
        XCTAssertEqual(remaining, 0)
    }

    func testAmbiguousWriteAcknowledgementReadsCurrentValueBeforeRollback() async throws {
        let client = ScriptedClient([
            .read(0, Data(text: "720P")), .read(0, Data(text: "720P")),
            .writeFailure(0, Data(text: "1080P")), .read(0, Data(text: "1080P"))
        ])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)
        let result = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu)
        XCTAssertEqual(result.verifiedValue, "1080P")
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.filter { $0.hasPrefix("write:") }.count, 1)
    }

    func testAmbiguousWriteAcknowledgementWithMismatchRollsBackOriginalBytes() async throws {
        let original = Data([0x41, 0xFF])
        let client = ScriptedClient([
            .read(0, original), .read(0, original),
            .writeFailure(0, Data(text: "1080P")), .read(0, Data(text: "unknown")),
            .write(0, original), .read(0, original)
        ])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)

        do {
            _ = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu)
            XCTFail("Expected rollback report")
        } catch let error as SettingTransactionError {
            XCTAssertEqual(error, .verificationFailedRollbackSucceeded)
        }

        let writes = await client.recordedWriteValues()
        XCTAssertEqual(writes, [Data(text: "1080P"), original])
    }

    func testCancellationAfterWriteMayHaveBeenSentReconcilesDesiredValue() async throws {
        let client = ScriptedClient([
            .read(0, Data(text: "720P")), .read(0, Data(text: "720P")),
            .writeCancellation(0, Data(text: "1080P")), .read(0, Data(text: "1080P"))
        ])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)

        let result = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu)

        XCTAssertEqual(result.verifiedValue, "1080P")
        let remaining = await client.remaining()
        XCTAssertEqual(remaining, 0)
    }

    func testCancellationBeforeWritePerformsNoWriteOrReadback() async throws {
        let client = ScriptedClient([.read(0, Data(text: "720P")), .readCancellation(0)])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)

        do {
            _ = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu)
            XCTFail("Expected cancellation")
        } catch is CancellationError { }

        let calls = await client.recordedCalls()
        let writes = await client.recordedWriteValues()
        XCTAssertEqual(calls, ["read:0", "read:0"])
        XCTAssertTrue(writes.isEmpty)
    }

    func testCancellationAfterPossibleWriteRollsBackWhenDesiredValueDidNotLand() async throws {
        let client = ScriptedClient([
            .read(0, Data(text: "720P")), .read(0, Data(text: "720P")),
            .writeCancellation(0, Data(text: "1080P")), .read(0, Data(text: "720P")),
            .write(0, Data(text: "720P")), .read(0, Data(text: "720P"))
        ])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)

        do {
            _ = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu)
            XCTFail("Expected reconciled cancellation")
        } catch is CancellationError { }

        let writes = await client.recordedWriteValues()
        let remaining = await client.remaining()
        XCTAssertEqual(writes, [Data(text: "1080P"), Data(text: "720P")])
        XCTAssertEqual(remaining, 0)
    }

    func testStalePreWriteReadAbortsWithoutWriteOrReadback() async throws {
        let client = ScriptedClient([.read(0, Data(text: "720P")), .read(0, Data(text: "changed"))])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)

        do {
            _ = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu)
            XCTFail("Expected stale confirmation")
        } catch let error as SettingTransactionError {
            XCTAssertEqual(error, .confirmationMismatch)
        }

        let calls = await client.recordedCalls()
        let writes = await client.recordedWriteValues()
        XCTAssertEqual(calls, ["read:0", "read:0"])
        XCTAssertTrue(writes.isEmpty)
    }

    func testRollbackVerificationFailureIsReported() async throws {
        let client = ScriptedClient([
            .read(0, Data(text: "720P")), .read(0, Data(text: "720P")),
            .write(0, Data(text: "1080P")), .read(0, Data(text: "corrupt")),
            .write(0, Data(text: "720P")), .read(0, Data(text: "still-corrupt"))
        ])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)

        do {
            _ = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu)
            XCTFail("Expected rollback failure")
        } catch let error as SettingTransactionError {
            XCTAssertEqual(error, .verificationFailedRollbackFailed)
        }
        let remaining = await client.remaining()
        XCTAssertEqual(remaining, 0)
    }

    func testInvalidUTF8OldValueRollsBackExactOriginalBytesAndDisplaysSafely() async throws {
        let oldBytes = Data([0x20, 0xFF, 0x00, 0x00])
        let trimmedOldBytes = Data([0x20, 0xFF])
        let client = ScriptedClient([
            .read(0, oldBytes), .read(0, oldBytes),
            .write(0, Data(text: "1080P")), .read(0, Data(text: "corrupt")),
            .write(0, trimmedOldBytes), .read(0, oldBytes)
        ])
        let service = SettingTransactionService(client: client, tokenKey: Data(text: "key"))
        let confirmation = try await service.prepare(id: 0, newValue: "1080P", menu: menu)
        XCTAssertEqual(confirmation.oldValue, "0x20ff")
        XCTAssertFalse(confirmation.oldValue.contains("�"))

        do {
            _ = try await service.apply(id: 0, newValue: "1080P", confirmation: confirmation, menu: menu)
            XCTFail("Expected rollback report")
        } catch let error as SettingTransactionError {
            XCTAssertEqual(error, .verificationFailedRollbackSucceeded)
        }

        let writes = await client.recordedWriteValues()
        let remaining = await client.remaining()
        XCTAssertEqual(writes, [Data(text: "1080P"), trimmedOldBytes])
        XCTAssertEqual(remaining, 0)
    }

    func testGenericSecretRedactionRemainsAvailableWithoutExposingPasswordWrites() {
        let configuration = DeviceConfiguration(values: [SettingPolicy.wifiPasswordID: Data(text: "never-return-this")])
        XCTAssertEqual(configuration.displayValue(for: SettingPolicy.wifiPasswordID), SettingPolicy.redacted)
        XCTAssertFalse(String(describing: configuration).contains("never-return-this"))
        XCTAssertFalse(SettingPolicy.cameraWritableIDs.contains(SettingPolicy.wifiPasswordID))
    }
}
