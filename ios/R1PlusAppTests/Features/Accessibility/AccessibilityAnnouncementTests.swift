import XCTest
@testable import R1PlusApp

@MainActor
final class AccessibilityAnnouncementTests: XCTestCase {
    func testQueuingAllowedExactOptionIsReflectedWithoutDeviceContact() async throws {
        let client = AnnouncementDeviceClient()
        let announcer = RecordingAccessibilityAnnouncer()
        let model = AppModel.testing(client: client, accessibilityAnnouncer: announcer)
        await model.refreshDevice()
        await client.clearRecordedCalls()
        announcer.clear()

        await model.selectSetting(id: 0, newValue: "1080P")

        let setting = try XCTUnwrap(model.deviceState.settings.first)
        XCTAssertEqual(setting.pendingValue, "1080P")
        XCTAssertEqual(setting.pendingOutcome, .queued)
        XCTAssertEqual(setting.pendingOutcome?.displayText, "Queued")
        let calls = await client.recordedCalls()
        XCTAssertTrue(calls.isEmpty)
        XCTAssertTrue(announcer.messages.isEmpty)
    }

    func testVerifiedReadyAutomaticApplyExposesSanitizedPerSettingOutcome() async throws {
        let client = AnnouncementDeviceClient()
        let announcer = RecordingAccessibilityAnnouncer()
        let model = AppModel.testing(client: client, accessibilityAnnouncer: announcer)
        await model.refreshDevice()
        await model.selectSetting(id: 0, newValue: "1080P")
        await client.clearRecordedCalls()
        announcer.clear()

        await model.verifyManualConnection()

        let setting = try XCTUnwrap(model.deviceState.settings.first)
        XCTAssertEqual(setting.value, "1080P")
        XCTAssertNil(setting.pendingValue)
        XCTAssertEqual(setting.pendingOutcome, .applied)
        XCTAssertEqual(setting.pendingOutcome?.displayText, "Applied and verified")
        XCTAssertEqual(model.deviceState.transactionMessage, "Queued settings were applied safely.")
        let calls = await client.recordedCalls()
        XCTAssertTrue(calls.contains("write:0:1080P"))
        XCTAssertEqual(announcer.messages, ["Connection successful"])
    }

    func testStaleQueuedIntentExposesSanitizedOutcomeAndRemainsQueued() async throws {
        let client = AnnouncementDeviceClient()
        let announcer = RecordingAccessibilityAnnouncer()
        let model = AppModel.testing(client: client, accessibilityAnnouncer: announcer)
        await model.refreshDevice()
        await model.selectSetting(id: 0, newValue: "1080P")
        await client.setMenuOptions(["720P"])
        await client.clearRecordedCalls()
        announcer.clear()

        await model.verifyManualConnection()

        let setting = try XCTUnwrap(model.deviceState.settings.first)
        XCTAssertEqual(setting.pendingValue, "1080P")
        XCTAssertEqual(setting.pendingOutcome, .stale)
        XCTAssertEqual(setting.pendingOutcome?.displayText, "No longer available")
        XCTAssertEqual(model.deviceState.transactionMessage, "Some queued settings still need attention.")
        let calls = await client.recordedCalls()
        XCTAssertFalse(calls.contains(where: { $0.hasPrefix("write:") }))
        XCTAssertEqual(announcer.messages, ["Connection successful"])
    }

    func testFailedQueuedIntentHidesRawErrorPayloadAndRemainsQueued() async throws {
        let client = AnnouncementDeviceClient()
        let announcer = RecordingAccessibilityAnnouncer()
        let model = AppModel.testing(client: client, accessibilityAnnouncer: announcer)
        await model.refreshDevice()
        await model.selectSetting(id: 0, newValue: "1080P")
        await client.failReads(after: 2, for: 0)
        await client.clearRecordedCalls()
        announcer.clear()

        await model.verifyManualConnection()

        let setting = try XCTUnwrap(model.deviceState.settings.first)
        XCTAssertEqual(setting.pendingValue, "1080P")
        XCTAssertEqual(setting.pendingOutcome, .failed)
        XCTAssertEqual(setting.pendingOutcome?.displayText, "Could not be applied")
        XCTAssertEqual(model.deviceState.transactionMessage, "Some queued settings still need attention.")
        let calls = await client.recordedCalls()
        XCTAssertFalse(calls.contains(where: { $0.hasPrefix("write:") }))
        XCTAssertEqual(announcer.messages, ["Connection successful"])

        let accessibilityFacingText = [
            setting.title,
            setting.value,
            setting.pendingValue,
            setting.pendingOutcome?.displayText,
            model.deviceState.transactionMessage
        ].compactMap { $0 } + announcer.messages
        XCTAssertFalse(accessibilityFacingText.contains(where: { $0.contains(AnnouncementError.rawPayloadMarker) }))
        XCTAssertFalse(accessibilityFacingText.contains(where: { $0.contains("192.168.25.1") || $0.contains("device-secret") }))
    }
}

@MainActor
private final class RecordingAccessibilityAnnouncer: AccessibilityAnnouncing {
    private(set) var messages: [String] = []
    func announce(_ message: String) { messages.append(message) }
    func clear() { messages.removeAll() }
}

private actor AnnouncementDeviceClient: DeviceClient {
    private var values: [UInt32: String] = [0: "720P"]
    private var menuOptions = ["1080P", "720P"]
    private var readCounts: [UInt32: Int] = [:]
    private var readFailureAfterCount: [UInt32: Int] = [:]
    private var calls: [String] = []

    func setMenuOptions(_ options: [String]) { menuOptions = options }
    func failReads(after count: Int, for id: UInt32) { readFailureAfterCount[id] = count }
    func clearRecordedCalls() { calls.removeAll() }
    func recordedCalls() -> [String] { calls }

    func request(group: UInt8, command: UInt8, payload: Data) async throws -> Data {
        if group == 0, command == 3 {
            calls.append("status")
            return Data("ready".utf8)
        }
        if group == 4, command == 0, payload.count == 4 {
            let id = try payload.readUInt32LE(at: 0)
            calls.append("read:\(id)")
            readCounts[id, default: 0] += 1
            if readCounts[id, default: 0] > readFailureAfterCount[id, default: .max] {
                throw AnnouncementError.rawDevicePayload
            }
            return Data((values[id] ?? "").utf8)
        }
        if group == 4, command == 1, payload.count >= 5 {
            let id = try payload.readUInt32LE(at: 0)
            let length = Int(payload[4])
            let value = payload.subdata(in: 5..<(5 + length)).settingBytesDisplayValue
            calls.append("write:\(id):\(value)")
            values[id] = value
            return Data()
        }
        throw AnnouncementError.unsupported
    }

    func requestMenu() async throws -> Data {
        calls.append("menu")
        let options = menuOptions.map { "<Option value='\($0)'/>" }.joined()
        return Data("<Menu><Setting id='0x000'>\(options)</Setting></Menu>".utf8)
    }
}

private enum AnnouncementError: LocalizedError {
    static let rawPayloadMarker = "RAW_DEVICE_PAYLOAD"

    case rawDevicePayload
    case unsupported

    var errorDescription: String? {
        switch self {
        case .rawDevicePayload: "\(Self.rawPayloadMarker): 192.168.25.1 device-secret"
        case .unsupported: "Unsupported request."
        }
    }
}
