import XCTest
@testable import R1PlusApp

private actor FakeIntercomDownloadClient: DeviceClient {
    var requests: [(group: UInt8, command: UInt8, payload: Data)] = []
    var chunks: [Data]
    var failRestore = false
    var restoreFailuresRemaining = 0
    var failModeSwitch = false
    var downloadError: Error?

    init(chunks: [Data] = [], downloadError: Error? = nil) {
        self.chunks = chunks
        self.downloadError = downloadError
    }

    func request(group: UInt8, command: UInt8, payload: Data) async throws -> Data {
        requests.append((group, command, payload))
        if group == 0, command == 0, payload == Data([2]), failModeSwitch {
            throw GPSocketError.device(-5)
        }
        if group == 0, command == 0, payload == Data([0]), failRestore {
            throw GPSocketError.device(-5)
        }
        if group == 0, command == 0, payload == Data([0]), restoreFailuresRemaining > 0 {
            restoreFailuresRemaining -= 1
            throw GPSocketError.device(-5)
        }
        return Data()
    }

    func download(group: UInt8, command: UInt8, payload: Data, onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        requests.append((group, command, payload))
        if let downloadError { throw downloadError }
        for chunk in chunks { try onChunk(chunk) }
    }

    func recordedRequests() -> [(group: UInt8, command: UInt8, payload: Data)] { requests }
}

final class IntercomDownloadTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("IntercomDownloadTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testDownloadStreamsChunksAtomicallyAndRestoresRecordMode() async throws {
        let directory = try temporaryDirectory()
        let chunks = [Data(repeating: 0x41, count: 64 * 1024), Data(repeating: 0x42, count: 32 * 1024)]
        let client = FakeIntercomDownloadClient(chunks: chunks)
        let reader = DeviceStorageReader(client: client)
        var reported: UInt64 = 0
        let outcome = await reader.download(
            index: 7,
            fileName: "FILE0007.MOV",
            expectedSize: 200_000,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            destinationDirectory: directory,
            onProgress: { reported = $0 }
        )
        guard case let .success(url) = outcome else { return XCTFail("Expected success, got \(outcome)") }
        XCTAssertEqual(try Data(contentsOf: url), chunks.reduce(Data(), +))
        XCTAssertEqual(reported, UInt64(chunks.reduce(0) { $0 + $1.count }))
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(files, ["FILE0007.MOV"])
        let requests = await client.recordedRequests()
        XCTAssertEqual(requests.first?.payload, Data([2]))
        XCTAssertEqual(requests.first(where: { $0.group == 3 && $0.command == 5 })?.payload, Data([8, 0]))
        XCTAssertEqual(requests.last?.group, 0)
        XCTAssertEqual(requests.last?.command, 0)
        XCTAssertEqual(requests.last?.payload, Data([0]))
        let restored = await reader.didRestoreRecordModeAfterLastListing()
        XCTAssertTrue(restored)
    }

    func testCancelledDownloadRemovesPartialAndRestoresRecordMode() async throws {
        let directory = try temporaryDirectory()
        let error = CancellationError()
        let client = FakeIntercomDownloadClient(downloadError: error)
        let reader = DeviceStorageReader(client: client)
        let outcome = await reader.download(
            index: 0,
            fileName: "FILE0001.MOV",
            expectedSize: 20_000_000,
            timestamp: .now,
            destinationDirectory: directory,
            onProgress: { _ in }
        )
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        let requests = await client.recordedRequests()
        XCTAssertEqual(requests.last?.payload, Data([0]))
        let restored = await reader.didRestoreRecordModeAfterLastListing()
        XCTAssertTrue(restored)
    }

    func testDownloadFailsClosedWhenRecordModeRestoreFails() async throws {
        let directory = try temporaryDirectory()
        let client = FakeIntercomDownloadClient(chunks: [Data(repeating: 0x41, count: 1_024)])
        await setFailRestore(client)
        let reader = DeviceStorageReader(client: client, restoreRetryDelays: [])
        let outcome = await reader.download(
            index: 0,
            fileName: "FILE0001.MOV",
            expectedSize: 2_000,
            timestamp: .now,
            destinationDirectory: directory,
            onProgress: { _ in }
        )
        XCTAssertEqual(outcome, .unavailable)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
        let restored = await reader.didRestoreRecordModeAfterLastListing()
        XCTAssertFalse(restored)
        _ = reader
    }

    func testDownloadRetriesRecordRestoreAfterBusyCameraAndStillPublishes() async throws {
        let directory = try temporaryDirectory()
        let chunks = [Data(repeating: 0x44, count: 4_096)]
        let client = FakeIntercomDownloadClient(chunks: chunks)
        await client.setRestoreFailures(2)
        let reader = DeviceStorageReader(client: client, restoreRetryDelays: [.milliseconds(1), .milliseconds(1), .milliseconds(1)])
        let outcome = await reader.download(
            index: 0,
            fileName: "FILE0001.MOV",
            expectedSize: 4_096,
            timestamp: .now,
            destinationDirectory: directory,
            onProgress: { _ in }
        )
        guard case let .success(url) = outcome else { return XCTFail("Expected success, got \(outcome)") }
        XCTAssertEqual(try Data(contentsOf: url), chunks[0])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["FILE0001.MOV"])
    }

    private func setFailRestore(_ client: FakeIntercomDownloadClient) async {
        await client.setFailRestore()
    }

    func testDeleteFilesAcknowledgesAndRestoresRecordMode() async throws {
        let client = FakeIntercomDownloadClient()
        let reader = DeviceStorageReader(client: client, restoreRetryDelays: [])
        let outcome = await reader.deleteFiles(fileNums: [8, 2])
        XCTAssertEqual(outcome.acknowledged, Set<UInt16>([8, 2]))
        XCTAssertTrue(outcome.restored)
        let requests = await client.recordedRequests()
        XCTAssertEqual(requests.first?.payload, Data([2]))
        let deletePayloads = requests.filter { $0.group == 3 && ($0.command == 7 || $0.command == 8) }.map(\.payload)
        XCTAssertEqual(deletePayloads, [Data([8, 0]), Data([2, 0])])
        XCTAssertEqual(requests.last?.group, 0)
        XCTAssertEqual(requests.last?.command, 0)
        XCTAssertEqual(requests.last?.payload, Data([0]))
    }


    func testSyncClockSendsOfficialVendorPayload() async {
        let client = FakeIntercomDownloadClient()
        let reader = DeviceStorageReader(client: client)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = calendar.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 9, minute: 8, second: 7))!
        let ok = await reader.syncClock(date: date)
        XCTAssertTrue(ok)
        let requests = await client.recordedRequests()
        let request = requests.first { $0.group == 0xFF && $0.command == 0 }
        let payload = request?.payload ?? Data()
        XCTAssertEqual(payload.count, 19)
        XCTAssertEqual(payload.prefix(12), Data([0x11, 17]) + Data("GPVENDOR".utf8) + Data([0, 0]))
        XCTAssertEqual(try payload.readUInt16LE(at: 12), 2026)
        XCTAssertEqual(Array(payload.suffix(5)), [12, 26, 9, 8, 7])
    }
}

private extension FakeIntercomDownloadClient {
    func setFailRestore() { failRestore = true }
    func setRestoreFailures(_ count: Int) { restoreFailuresRemaining = count }
}
