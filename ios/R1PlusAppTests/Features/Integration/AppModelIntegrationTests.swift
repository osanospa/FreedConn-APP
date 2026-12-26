import XCTest
import UIKit
@testable import R1PlusApp

private actor IntegrationDeviceClient: DeviceClient {
    var values: [UInt32: Data]
    var status: Result<Data, Error>
    var menu: Result<Data, Error>
    var storageFileCount: Result<Data, Error>
    var storagePages: [UInt8: Result<Data, Error>]
    var playbackSwitch: Result<Data, Error>
    var recordRestore: Result<Data, Error>
    var readFailures: Set<UInt32>
    var readFailureAfterCount: [UInt32: Int]
    var readCancellationAfterCount: [UInt32: Int]
    var writeFailures: Set<UInt32>
    var downloadHandler: (@Sendable (Data, @Sendable (Data) throws -> Void) async throws -> Void)?
    private var readCounts: [UInt32: Int] = [:]
    private(set) var calls: [String] = []

    init(
        status: Result<Data, Error> = .success(Data("ready".utf8)),
        values: [UInt32: Data] = [:],
        menu: Result<Data, Error> = .success(Data("<Menu/>".utf8)),
        storageFileCount: Result<Data, Error> = .success(Data([0x00])),
        storagePages: [UInt8: Result<Data, Error>] = [:],
        playbackSwitch: Result<Data, Error> = .success(Data()),
        recordRestore: Result<Data, Error> = .success(Data()),
        readFailures: Set<UInt32> = [],
        readFailureAfterCount: [UInt32: Int] = [:],
        readCancellationAfterCount: [UInt32: Int] = [:],
        writeFailures: Set<UInt32> = [],
        downloadHandler: (@Sendable (Data, @Sendable (Data) throws -> Void) async throws -> Void)? = nil
    ) {
        self.status = status
        self.values = values
        self.menu = menu
        self.storageFileCount = storageFileCount
        self.storagePages = storagePages
        self.playbackSwitch = playbackSwitch
        self.recordRestore = recordRestore
        self.readFailures = readFailures
        self.readFailureAfterCount = readFailureAfterCount
        self.readCancellationAfterCount = readCancellationAfterCount
        self.writeFailures = writeFailures
        self.downloadHandler = downloadHandler
    }

    func request(group: UInt8, command: UInt8, payload: Data) async throws -> Data {
        if group == 0, command == 0, payload == Data([2]) {
            calls.append("mode:2")
            return try playbackSwitch.get()
        }
        if group == 0, command == 0, payload == Data([0]) {
            calls.append("mode:0")
            return try recordRestore.get()
        }
        if group == 0, command == 3 { calls.append("status"); return try status.get() }
        if group == 3, command == 2, payload.isEmpty {
            calls.append("storage-count")
            return try storageFileCount.get()
        }
        if group == 3, command == 3, payload.count == 3, payload[0] == 0 {
            let start = UInt16(payload[1]) | (UInt16(payload[2]) << 8)
            let payloadHex = payload.map { String(format: "%02x", $0) }.joined()
            calls.append("storage-page:\(start):\(payloadHex)")
            return try storagePages[UInt8(truncatingIfNeeded: start), default: .failure(IntegrationError.unsupported)].get()
        }
        if group == 4, command == 0, payload.count == 4 {
            let id = try payload.readUInt32LE(at: 0)
            calls.append("read:\(id)")
            readCounts[id, default: 0] += 1
            if readCounts[id, default: 0] > readCancellationAfterCount[id, default: Int.max] {
                throw CancellationError()
            }
            if readFailures.contains(id) || readCounts[id, default: 0] > readFailureAfterCount[id, default: Int.max] {
                throw IntegrationError.unsupported
            }
            return values[id] ?? Data()
        }
        if group == 4, command == 1, payload.count >= 5 {
            let id = try payload.readUInt32LE(at: 0)
            let length = Int(payload[4])
            let value = payload.subdata(in: 5..<(5 + length))
            let display = value.allSatisfy { (0x20...0x7e).contains($0) }
                ? String(decoding: value, as: UTF8.self)
                : value.map { String(format: "%02x", $0) }.joined()
            calls.append("write:\(id):\(display)")
            if writeFailures.contains(id) { throw IntegrationError.unsupported }
            values[id] = value
            return Data()
        }
        throw IntegrationError.unsupported
    }

    func requestMenu() async throws -> Data { calls.append("menu"); return try menu.get() }

    func download(group: UInt8, command: UInt8, payload: Data, onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        calls.append("download:\(group):\(command)")
        calls.append("download-payload:\(payload.map { String(format: "%02x", $0) }.joined())")
        if let downloadHandler {
            try await downloadHandler(payload, onChunk)
            return
        }
        _ = try await request(group: group, command: command, payload: payload)
    }
    func recordedCalls() -> [String] { calls }
    func clearCalls() { calls = [] }
}

private enum IntegrationError: Error { case unsupported }

private func storagePage(sizesKB: [UInt32]) -> Data {
    remoteStoragePage(entries: sizesKB.enumerated().map { index, sizeKB in
        (0x41, UInt16(index + 1), 24, 1, 1, 0, 0, 0, sizeKB)
    })
}

private func remoteStoragePage(entries: [(UInt8, UInt16, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt32)]) -> Data {
    var page = Data([UInt8(entries.count)])
    for (kind, fileNum, year, month, day, hour, minute, second, sizeKB) in entries {
        page.append(kind)
        page.append(UInt8(truncatingIfNeeded: fileNum))
        page.append(UInt8(truncatingIfNeeded: fileNum >> 8))
        page.append(contentsOf: [year, month, day, hour, minute, second])
        page.append(UInt8(truncatingIfNeeded: sizeKB))
        page.append(UInt8(truncatingIfNeeded: sizeKB >> 8))
        page.append(UInt8(truncatingIfNeeded: sizeKB >> 16))
        page.append(UInt8(truncatingIfNeeded: sizeKB >> 24))
    }
    return page
}

private actor ScriptedPasswordStore: WiFiPasswordStoring {
    private var loadContinuations: [CheckedContinuation<String?, Error>] = []
    private(set) var savedPasswords: [String] = []
    private(set) var deleteCount = 0

    func load() async throws -> String? {
        try await withCheckedThrowingContinuation { loadContinuations.append($0) }
    }

    func save(_ password: String) async throws { savedPasswords.append(password) }
    func delete() async throws { deleteCount += 1 }
    func resumeLoad(at index: Int = 0, with result: Result<String?, Error>) { loadContinuations[index].resume(with: result) }
    func pendingLoads() -> Int { loadContinuations.count }
    func snapshot() -> (saved: [String], deletes: Int) { (savedPasswords, deleteCount) }
}

private actor ScriptedModelProbe: LocalNetworkProbing {
    private let result: Result<Void, Error>
    private(set) var attempts = 0
    init(_ result: Result<Void, Error>) { self.result = result }
    func probe() async throws {
        attempts += 1
        try result.get()
    }
    func count() -> Int { attempts }
}

private actor SequencedModelProbe: LocalNetworkProbing {
    private var results: [Result<Void, Error>]
    private(set) var attempts = 0

    init(_ results: [Result<Void, Error>]) { self.results = results }

    func probe() async throws {
        attempts += 1
        guard !results.isEmpty else { throw IntegrationError.unsupported }
        try results.removeFirst().get()
    }

    func count() -> Int { attempts }
}

private actor RecoverySleepRecorder {
    private(set) var delays: [Duration] = []
    private let blocks: Bool

    init(blocks: Bool = false) { self.blocks = blocks }

    func sleep(_ delay: Duration) async throws {
        delays.append(delay)
        if blocks { try await Task.sleep(for: .seconds(30)) }
    }

    func snapshot() -> [Duration] { delays }
}

private final class TestNetworkPathObserver: NetworkPathObserving, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (NetworkPathAvailability) -> Void)?
    private(set) var startCount = 0
    private(set) var cancelCount = 0

    func start(_ updateHandler: @escaping @Sendable (NetworkPathAvailability) -> Void) {
        lock.withLock {
            handler = updateHandler
            startCount += 1
        }
    }

    func cancel() {
        lock.withLock {
            handler = nil
            cancelCount += 1
        }
    }

    func send(_ availability: NetworkPathAvailability) {
        lock.withLock { handler }?(availability)
    }
}

private actor BlockingModelProbe: LocalNetworkProbing {
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var activeCount = 0
    private var maximumActiveCount = 0

    func probe() async throws {
        activeCount += 1
        maximumActiveCount = max(maximumActiveCount, activeCount)
        defer { activeCount -= 1 }
        await withCheckedContinuation { continuations.append($0) }
        try Task.checkCancellation()
    }

    func isPending() -> Bool { !continuations.isEmpty }
    func maximumConcurrentCount() -> Int { maximumActiveCount }
    func resume() {
        guard !continuations.isEmpty else { return }
        continuations.removeFirst().resume()
    }
}

private actor RecordingFailureAnnouncer: PreRideFailureAnnouncing {
    private(set) var summaries: [PreRideFailureSummary] = []
    private(set) var cancellationCount = 0

    func announce(_ summary: PreRideFailureSummary) async { summaries.append(summary) }
    func cancel() async { cancellationCount += 1 }
    func snapshot() -> (summaries: [PreRideFailureSummary], cancellations: Int) {
        (summaries, cancellationCount)
    }
}

private actor ScriptedDiagnostics: BoundedDiagnosticsRunning {
    private let results: [DeviceDiagnostic]
    private let blocks: Bool
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private(set) var runCount = 0

    init(results: [DeviceDiagnostic], blocks: Bool = false) {
        self.results = results
        self.blocks = blocks
    }

    func runKnownEndpoints() async -> [DeviceDiagnostic] {
        runCount += 1
        if blocks { await withCheckedContinuation { continuations.append($0) } }
        return results
    }

    func pendingRuns() -> Int { continuations.count }
    func resumeAll() {
        let pending = continuations
        continuations.removeAll()
        pending.forEach { $0.resume() }
    }
    func runs() -> Int { runCount }
}

private actor RecordingPreviewSession: LivePreviewSession {
    private var frameContinuation: CheckedContinuation<MJPEGFrame, Error>?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func start() async throws { startCount += 1 }
    func nextFrame() async throws -> MJPEGFrame {
        try await withCheckedThrowingContinuation { frameContinuation = $0 }
    }
    func stop() async {
        stopCount += 1
        frameContinuation?.resume(throwing: CancellationError())
        frameContinuation = nil
    }
    func counts() -> (starts: Int, stops: Int) { (startCount, stopCount) }
}

private actor RecordingPhotoSaver: IntercomVideoPhotoSaving {
    private(set) var savedURLs: [URL] = []
    func saveMedia(at url: URL) async -> Bool {
        savedURLs.append(url)
        return true
    }
    func urls() -> [URL] { savedURLs }
}

private actor DownloadGate {
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiter: CheckedContinuation<Void, Never>?
    private var entered = false
    private var released = false

    func enter() async {
        entered = true
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
        if !released {
            await withCheckedContinuation { releaseWaiter = $0 }
        }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

@MainActor
final class AppModelIntegrationTests: XCTestCase {
    func testActiveSatisfiedWiFiAutomaticallyVerifiesRefreshesAndStartsPreviewWithoutJoining() async {
        let pathObserver = TestNetworkPathObserver()
        let probe = ScriptedModelProbe(.success(()))
        let session = RecordingPreviewSession()
        let model = makeModel(
            probe: probe,
            preview: LivePreviewModel(session: session),
            pathObserver: pathObserver
        )

        await model.lifecycle.scenePhaseChanged(.active)
        pathObserver.send(.satisfiedWiFi)

        await waitUntil {
            let probeCount = await probe.count()
            let starts = await session.counts().starts
            return probeCount == 1 && starts == 1
        }
        XCTAssertEqual(model.rideState.deviceStatus, L10n.text("Connected"))
        XCTAssertEqual(pathObserver.startCount, 1)
        await model.preview.cancelAndWait()
    }

    func testSatisfiedNonWiFiReachableEndpointConnectsAndStartsPreviewWithoutJoining() async {
        let pathObserver = TestNetworkPathObserver()
        let probe = ScriptedModelProbe(.success(()))
        let joiner = CountingWiFiJoiner()
        let session = RecordingPreviewSession()
        let coordinator = ConnectionCoordinator(
            joiner: joiner,
            probe: probe,
            retryPolicy: .init(maxProbeAttempts: 1, delays: [])
        )
        let model = makeModel(
            connectionCoordinator: coordinator,
            preview: LivePreviewModel(session: session),
            pathObserver: pathObserver
        )

        await model.lifecycle.scenePhaseChanged(.active)
        pathObserver.send(.satisfiedNonWiFi)

        await waitUntil {
            let probeCount = await probe.count()
            let starts = await session.counts().starts
            return probeCount == 1 && starts == 1
        }
        XCTAssertEqual(model.rideState.deviceStatus, L10n.text("Connected"))
        let joinCount = await joiner.receivedCount()
        XCTAssertEqual(joinCount, 0)
        await model.preview.cancelAndWait()
    }

    func testReachablePathFlappingKeepsConnectedPreviewStable() async {
        let pathObserver = TestNetworkPathObserver()
        let probe = ScriptedModelProbe(.success(()))
        let session = RecordingPreviewSession()
        let model = makeModel(probe: probe, preview: LivePreviewModel(session: session), pathObserver: pathObserver)

        await model.lifecycle.scenePhaseChanged(.active)
        pathObserver.send(.satisfiedWiFi)
        await waitUntil { await session.counts().starts == 1 }

        pathObserver.send(.satisfiedNonWiFi)
        await waitUntil { await probe.count() == 2 }
        pathObserver.send(.unsatisfied)
        await waitUntil { await probe.count() == 3 }

        let previewCounts = await session.counts()
        XCTAssertEqual(model.rideState.deviceStatus, L10n.text("Connected"))
        XCTAssertEqual(previewCounts.starts, 1)
        XCTAssertEqual(previewCounts.stops, 0)
        await model.preview.cancelAndWait()
    }

    func testAutomaticRecoveryUsesBoundedBackoffAndSuccessResetsCycleAndStartsPreview() async {
        let pathObserver = TestNetworkPathObserver()
        let probe = SequencedModelProbe([
            .failure(IntegrationError.unsupported),
            .failure(IntegrationError.unsupported),
            .success(()),
            .success(())
        ])
        let sleeps = RecoverySleepRecorder()
        let session = RecordingPreviewSession()
        let model = makeModel(
            probe: probe,
            preview: LivePreviewModel(session: session),
            pathObserver: pathObserver,
            automaticRecoveryPolicy: .init(maxAttempts: 6, delays: [.seconds(2), .seconds(4), .seconds(8), .seconds(15)]),
            automaticRecoverySleep: { try await sleeps.sleep($0) }
        )

        await model.lifecycle.scenePhaseChanged(.active)
        pathObserver.send(.satisfiedNonWiFi)
        await waitUntil { await session.counts().starts == 1 }

        let probeCountAfterSuccess = await probe.count()
        let recordedDelays = await sleeps.snapshot()
        XCTAssertEqual(probeCountAfterSuccess, 3)
        XCTAssertEqual(recordedDelays, [.seconds(2), .seconds(4)])

        pathObserver.send(.satisfiedWiFi)
        await waitUntil { await probe.count() == 4 }
        let resetDelays = await sleeps.snapshot()
        let startCount = await session.counts().starts
        XCTAssertEqual(resetDelays, [.seconds(2), .seconds(4)])
        XCTAssertEqual(startCount, 1)
        await model.preview.cancelAndWait()
    }

    func testAutomaticRecoveryStopsAtSixAttemptsAndRepeatsLastDelay() async {
        let pathObserver = TestNetworkPathObserver()
        let probe = ScriptedModelProbe(.failure(IntegrationError.unsupported))
        let sleeps = RecoverySleepRecorder()
        let model = makeModel(
            probe: probe,
            pathObserver: pathObserver,
            automaticRecoveryPolicy: .init(maxAttempts: 6, delays: [.seconds(2), .seconds(4), .seconds(8), .seconds(15)]),
            automaticRecoverySleep: { try await sleeps.sleep($0) }
        )

        await model.lifecycle.scenePhaseChanged(.active)
        pathObserver.send(.unsatisfied)
        await waitUntil { await probe.count() == 6 }
        await waitUntil { model.rideState.deviceStatus == L10n.text("Not connected") }

        let recordedDelays = await sleeps.snapshot()
        XCTAssertEqual(recordedDelays, [.seconds(2), .seconds(4), .seconds(8), .seconds(15), .seconds(15)])
        await Task.yield()
        let probeCount = await probe.count()
        XCTAssertEqual(probeCount, 6)
    }

    func testBackgroundCancelsAutomaticBackoffAndPreventsFurtherProbes() async {
        let pathObserver = TestNetworkPathObserver()
        let probe = ScriptedModelProbe(.failure(IntegrationError.unsupported))
        let sleeps = RecoverySleepRecorder(blocks: true)
        let model = makeModel(
            probe: probe,
            pathObserver: pathObserver,
            automaticRecoveryPolicy: .init(maxAttempts: 6, delays: [.seconds(2)]),
            automaticRecoverySleep: { try await sleeps.sleep($0) }
        )

        await model.lifecycle.scenePhaseChanged(.active)
        pathObserver.send(.satisfiedWiFi)
        await waitUntil { await sleeps.snapshot().count == 1 }

        await model.lifecycle.scenePhaseChanged(.background)
        await Task.yield()

        let probeCount = await probe.count()
        XCTAssertEqual(probeCount, 1)
        XCTAssertEqual(pathObserver.cancelCount, 1)
    }

    func testOpeningManualSetupSupersedesAutomaticRecoveryWithoutWiFiJoin() async {
        let pathObserver = TestNetworkPathObserver()
        let probe = BlockingModelProbe()
        let joiner = CountingWiFiJoiner()
        let coordinator = ConnectionCoordinator(
            joiner: joiner,
            probe: probe,
            retryPolicy: .init(maxProbeAttempts: 1, delays: [])
        )
        let model = makeModel(connectionCoordinator: coordinator, pathObserver: pathObserver)

        await model.lifecycle.scenePhaseChanged(.active)
        pathObserver.send(.satisfiedWiFi)
        await waitUntil { await probe.isPending() }

        model.presentConnectionSetup()
        model.startManualConnectionVerification()
        await probe.resume()
        await waitUntil { await probe.isPending() }
        await probe.resume()
        await waitUntil { model.connectionSetup.phase == .verifiedSuccess }

        let joinCount = await joiner.receivedCount()
        let maximumConcurrent = await probe.maximumConcurrentCount()
        XCTAssertEqual(joinCount, 0)
        XCTAssertEqual(maximumConcurrent, 1)
        XCTAssertTrue(model.connectionSetup.isPresented)
    }

    func testVerifiedReadyAutoStartsPreviewButRefreshAndPreRideDoNot() async {
        let session = RecordingPreviewSession()
        let client = IntegrationDeviceClient(
            storageFileCount: .success(Data([1])),
            storagePages: [0: .success(storagePage(sizesKB: [1]))]
        )
        let model = makeModel(client: client, diagnostics: ScriptedDiagnostics(results: reachableDiagnostics), preview: LivePreviewModel(session: session))

        await model.refreshDevice()
        let startsBeforeReady = await session.counts().starts
        let callsBeforeReady = await client.recordedCalls()
        XCTAssertEqual(startsBeforeReady, 0)
        XCTAssertFalse(callsBeforeReady.contains("mode:2"))

        await model.verifyManualConnection()
        await waitUntil { await session.counts().starts == 1 }
        XCTAssertEqual(model.preview.state, LivePreviewState.starting)

        model.startPreRideCheck()
        await waitUntil { model.rideState.preRideCheck == PreRideCheckState.completed(failures: []) }
        let startsAfterPreRide = await session.counts().starts
        let callsAfterPreRide = await client.recordedCalls()
        XCTAssertEqual(startsAfterPreRide, 1)
        XCTAssertFalse(callsAfterPreRide.contains("mode:2"))
        await model.preview.cancelAndWait()
    }

    func testOpeningLibraryStopsPreviewListsInPlaybackRestoresAndResumes() async {
        let session = RecordingPreviewSession()
        let client = IntegrationDeviceClient(
            storageFileCount: .success(Data([1])),
            storagePages: [0: .success(storagePage(sizesKB: [1]))]
        )
        let model = makeModel(client: client, preview: LivePreviewModel(session: session))
        await model.verifyManualConnection()
        await waitUntil { await session.counts().starts == 1 }

        model.destination = .library
        await waitUntil {
            let calls = await client.recordedCalls()
            return calls.contains("mode:0") && model.libraryState.remoteItems.count == 1
        }

        let calls = await client.recordedCalls()
        let previewCounts = await session.counts()
        guard let playback = calls.firstIndex(of: "mode:2"),
              let restore = calls.firstIndex(of: "mode:0") else {
            return XCTFail("Expected playback and record mode commands")
        }
        XCTAssertLessThan(playback, restore)
        XCTAssertEqual(previewCounts.stops, 1)
        XCTAssertEqual(previewCounts.starts, 1)
        XCTAssertEqual(model.libraryState.remoteItems.count, 1)

        model.destination = .ride
        await waitUntil { await session.counts().starts == 2 }
        await model.preview.cancelAndWait()
    }

    func testSetupReadyAutoStartsPreview() async {
        let session = RecordingPreviewSession()
        let model = makeModel(preview: LivePreviewModel(session: session))

        await model.connectFromSetup()

        await waitUntil { await session.counts().starts == 1 }
        await model.preview.cancelAndWait()
    }

    func testManualStopSuppressesForegroundRestartUntilReconnect() async {
        let session = RecordingPreviewSession()
        let model = makeModel(preview: LivePreviewModel(session: session))
        await model.verifyManualConnection()
        await waitUntil { await session.counts().starts == 1 }

        model.stopPreview()
        await waitUntil { model.preview.state == LivePreviewState.stopped }
        await model.lifecycle.scenePhaseChanged(.active)
        await Task.yield()
        let startsAfterActive = await session.counts().starts
        XCTAssertEqual(startsAfterActive, 1)

        await model.lifecycle.scenePhaseChanged(.background)
        XCTAssertEqual(model.preview.state, LivePreviewState.idle)
        await model.lifecycle.scenePhaseChanged(.active)
        let startsAfterBackground = await session.counts().starts
        XCTAssertEqual(startsAfterBackground, 1)

        await model.verifyManualConnection()
        await waitUntil { await session.counts().starts == 2 }
        await model.preview.cancelAndWait()
    }

    func testForegroundRestartsVerifiedPreviewAfterLifecycleStopWhenNotManuallySuppressed() async {
        let session = RecordingPreviewSession()
        let model = makeModel(preview: LivePreviewModel(session: session))
        await model.verifyManualConnection()
        await waitUntil { await session.counts().starts == 1 }

        await model.preview.cancelAndWait()
        await model.lifecycle.scenePhaseChanged(.active)

        await waitUntil { await session.counts().starts == 2 }
        await model.preview.cancelAndWait()
    }

    func testPreRideFromOfflineNeverStartsPreview() async {
        let session = RecordingPreviewSession()
        let model = makeModel(diagnostics: ScriptedDiagnostics(results: reachableDiagnostics), preview: LivePreviewModel(session: session))

        model.startPreRideCheck()
        await waitUntil { model.rideState.preRideCheck == PreRideCheckState.completed(failures: []) }

        let offlineStarts = await session.counts().starts
        XCTAssertEqual(offlineStarts, 0)
        XCTAssertEqual(model.preview.state, LivePreviewState.idle)
    }

    func testSelectionQueuesOfflineWithoutDeviceContactAndSelectingCurrentRemovesIntent() async throws {
        let fixture = try makePendingFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        try await store.replaceValidatedCatalog(with: [
            SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"])
        ])
        let client = IntegrationDeviceClient()
        let model = makeModel(client: client, pendingStore: store)
        await model.reloadPendingSettings()

        await model.selectSetting(id: 0, newValue: "720P")

        let callsAfterQueue = await client.recordedCalls()
        let pendingAfterQueue = try await store.load().pending
        XCTAssertTrue(callsAfterQueue.isEmpty)
        XCTAssertEqual(model.deviceState.settings.first?.pendingValue, "720P")
        XCTAssertEqual(pendingAfterQueue, [PendingSettingIntent(parameterID: 0, value: "720P")])

        await model.selectSetting(id: 0, newValue: "1080P")

        let callsAfterRemoval = await client.recordedCalls()
        let pendingAfterRemoval = try await store.load().pending
        XCTAssertTrue(callsAfterRemoval.isEmpty)
        XCTAssertTrue(pendingAfterRemoval.isEmpty)
    }

    func testCancellationLeavesPendingIntentAndDoesNotWrite() async throws {
        let fixture = try makePendingFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        try await store.replaceValidatedCatalog(with: [
            SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"])
        ])
        try await store.select(id: 0, value: "720P")
        let menu = "<Menu><Setting id='0x000'><Option value='1080P'/><Option value='720P'/></Setting></Menu>"
        let client = IntegrationDeviceClient(
            values: [0: Data("1080P".utf8)],
            menu: .success(Data(menu.utf8)),
            readCancellationAfterCount: [0: 1]
        )
        let model = makeModel(client: client, pendingStore: store)

        await model.verifyManualConnection()

        let pending = try await store.load().pending
        let calls = await client.recordedCalls()
        XCTAssertEqual(pending, [PendingSettingIntent(parameterID: 0, value: "720P")])
        XCTAssertFalse(calls.contains(where: { $0.hasPrefix("write:") }))
        XCTAssertEqual(model.deviceState.settings.first?.pendingOutcome, .cancelled)
    }

    func testVerifiedManualReadyRefreshesThenAppliesPendingSequentially() async throws {
        let fixture = try makePendingFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        let catalog = [
            SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"]),
            SafeDeviceSetting(parameterID: 4, title: "Wide dynamic range", value: "ON", options: ["ON", "OFF"])
        ]
        try await store.replaceValidatedCatalog(with: catalog)
        try await store.select(id: 0, value: "720P")
        try await store.select(id: 4, value: "OFF")
        let menu = "<Menu><Setting id='0x000'><Option value='1080P'/><Option value='720P'/></Setting><Setting id='0x004'><Option value='ON'/><Option value='OFF'/></Setting></Menu>"
        let client = IntegrationDeviceClient(values: [0: Data("1080P".utf8), 4: Data("ON".utf8)], menu: .success(Data(menu.utf8)))
        let model = makeModel(client: client, pendingStore: store)

        await model.verifyManualConnection()

        let pendingAfterApply = try await store.load().pending
        let calls = await client.recordedCalls()
        XCTAssertTrue(pendingAfterApply.isEmpty)
        XCTAssertEqual(calls, [
            "status", "storage-count", "menu", "read:0", "read:4",
            "read:0", "read:0", "write:0:720P", "read:0",
            "read:4", "read:4", "write:4:OFF", "read:4"
        ])
        XCTAssertEqual(model.deviceState.settings.map(\.value), ["720P", "OFF"])
        XCTAssertEqual(model.deviceState.settings.map(\.pendingOutcome), [.applied, .applied])
    }

    func testVerifiedReadyRemovesUnchangedAndKeepsStaleOrFailedIntentsIsolated() async throws {
        let fixture = try makePendingFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        try await store.replaceValidatedCatalog(with: [
            SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"]),
            SafeDeviceSetting(parameterID: 4, title: "Wide dynamic range", value: "ON", options: ["ON", "OFF"]),
            SafeDeviceSetting(parameterID: 5, title: "Recording audio", value: "ON", options: ["ON", "OFF"])
        ])
        try await store.select(id: 0, value: "720P")
        try await store.select(id: 4, value: "OFF")
        try await store.select(id: 5, value: "OFF")
        let menu = "<Menu><Setting id='0x000'><Option value='1080P'/><Option value='720P'/></Setting><Setting id='0x004'><Option value='ON'/></Setting><Setting id='0x005'><Option value='ON'/><Option value='OFF'/></Setting></Menu>"
        let client = IntegrationDeviceClient(
            values: [0: Data("720P".utf8), 4: Data("ON".utf8), 5: Data("ON".utf8)],
            menu: .success(Data(menu.utf8)),
            readFailureAfterCount: [5: 1]
        )
        let model = makeModel(client: client, pendingStore: store)

        await model.verifyManualConnection()

        let remaining = try await store.load().pending
        let calls = await client.recordedCalls()
        XCTAssertEqual(remaining, [
            PendingSettingIntent(parameterID: 4, value: "OFF"),
            PendingSettingIntent(parameterID: 5, value: "OFF")
        ])
        XCTAssertFalse(calls.contains("write:4:OFF"))
        XCTAssertFalse(calls.contains("write:5:OFF"))
        XCTAssertEqual(model.deviceState.settings.first(where: { $0.parameterID == 0 })?.pendingOutcome, .unchanged)
        XCTAssertEqual(model.deviceState.settings.first(where: { $0.parameterID == 4 })?.pendingOutcome, .stale)
        XCTAssertEqual(model.deviceState.settings.first(where: { $0.parameterID == 5 })?.pendingOutcome, .failed)
    }

    func testOnlyVerifiedReadyFlowsApplyPendingAndForbiddenTriggersDoNot() async throws {
        let fixture = try makePendingFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        try await store.replaceValidatedCatalog(with: [
            SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"])
        ])
        try await store.select(id: 0, value: "720P")
        let menu = "<Menu><Setting id='0x000'><Option value='1080P'/><Option value='720P'/></Setting></Menu>"
        let client = IntegrationDeviceClient(values: [0: Data("1080P".utf8)], menu: .success(Data(menu.utf8)))
        let model = makeModel(client: client, pendingStore: store)

        await model.refreshDevice()
        model.startPreview()
        model.startBluetoothProbe()
        model.startDiagnostics()
        model.startPreRideCheck()
        await waitUntil { model.rideState.preRideCheck != .running }
        await model.lifecycle.scenePhaseChanged(.background)
        await model.lifecycle.scenePhaseChanged(.active)

        let calls = await client.recordedCalls()
        let remaining = try await store.load().pending
        XCTAssertFalse(calls.contains(where: { $0.hasPrefix("write:") }))
        XCTAssertEqual(remaining, [PendingSettingIntent(parameterID: 0, value: "720P")])
    }

    func testExplicitRemovalDeletesOnlyRequestedPendingSelection() async throws {
        let fixture = try makePendingFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        try await store.replaceValidatedCatalog(with: [
            SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"]),
            SafeDeviceSetting(parameterID: 4, title: "Wide dynamic range", value: "ON", options: ["ON", "OFF"])
        ])
        try await store.select(id: 0, value: "720P")
        try await store.select(id: 4, value: "OFF")
        let model = makeModel(pendingStore: store)
        await model.reloadPendingSettings()

        await model.removePendingSetting(id: 0)

        let remaining = try await store.load().pending
        XCTAssertEqual(remaining, [PendingSettingIntent(parameterID: 4, value: "OFF")])
        XCTAssertNil(model.deviceState.settings.first(where: { $0.parameterID == 0 })?.pendingValue)
        XCTAssertEqual(model.deviceState.settings.first(where: { $0.parameterID == 4 })?.pendingValue, "OFF")
    }

    func testConnectionSetupReadyAlsoAppliesPending() async throws {
        let fixture = try makePendingFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        try await store.replaceValidatedCatalog(with: [
            SafeDeviceSetting(parameterID: 0, title: "Video resolution", value: "1080P", options: ["1080P", "720P"])
        ])
        try await store.select(id: 0, value: "720P")
        let menu = "<Menu><Setting id='0x000'><Option value='1080P'/><Option value='720P'/></Setting></Menu>"
        let client = IntegrationDeviceClient(values: [0: Data("1080P".utf8)], menu: .success(Data(menu.utf8)))
        let model = makeModel(client: client, pendingStore: store)

        await model.connectFromSetup()

        let remaining = try await store.load().pending
        let calls = await client.recordedCalls()
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertTrue(calls.contains("write:0:720P"))
    }

    func testFirstInstallStartsOfflineWithNoFixtureData() {
        let model = AppModel.testing(client: IntegrationDeviceClient())

        XCTAssertEqual(model.repository.state, .disconnected)
        XCTAssertEqual(model.rideState, .initial)
        XCTAssertEqual(model.libraryState, .loading)
        XCTAssertEqual(model.deviceState.connection, .offline)
        XCTAssertTrue(model.deviceState.settings.isEmpty)
        XCTAssertEqual(model.deviceState.bluetooth.probeState, .notStarted)
        XCTAssertFalse(model.deviceState.bluetooth.cameraControlConfirmed)
        XCTAssertTrue(model.deviceState.diagnostics.isEmpty)
        XCTAssertEqual(model.settingsState, .initial)
    }

    func testNestedMenuMapsRawBytesToVisibleNamesAcrossCategories() async {
        let menu = """
        <Menu><Categories>
          <Category><Name>Record</Name><Settings>
            <Setting><Name>Resolution</Name><ID>0x000</ID><Values><Value><Name>1080FHD 1920x1080</Name><ID>0x00</ID></Value></Values></Setting>
            <Setting><Name>Exposure</Name><ID>0x001</ID><Values><Value><Name>-1/3</Name><ID>0x07</ID></Value></Values></Setting>
          </Settings></Category>
          <Category><Name>Capture</Name><Settings>
            <Setting><Name>White Balance</Name><ID>0x108</ID><Values><Value><Name>Cloudy</Name><ID>0x02</ID></Value></Values></Setting>
          </Settings></Category>
          <Category><Name>System</Name><Settings>
            <Setting><Name>Date/Time</Name><ID>0x205</ID><Values><Value><Name>DD/MM/YY</Name><ID>0x02</ID></Value></Values></Setting>
          </Settings></Category>
        </Categories></Menu>
        """
        let client = IntegrationDeviceClient(values: [
            0x000: Data([0x00]), 0x001: Data([0x07]), 0x108: Data([0x02]), 0x205: Data([0x02])
        ], menu: .success(Data(menu.utf8)))
        let model = AppModel.testing(client: client)

        await model.refreshDevice()

        XCTAssertEqual(model.deviceState.settings.map(\.parameterID), [0x000, 0x001, 0x108, 0x205])
        XCTAssertEqual(model.deviceState.settings.map(\.value), ["1080FHD 1920x1080", "-1/3", "Cloudy", "DD/MM/YY"])
        XCTAssertEqual(model.deviceState.settingGroups.map(\.category), [.record, .capture, .system])
    }

    func testVerifiedReadyAppliesNewCaptureSettingUsingRawWireID() async throws {
        let fixture = try makePendingFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        try await store.replaceValidatedCatalog(with: [
            SafeDeviceSetting(parameterID: 0x108, title: "White balance", value: "Auto", options: ["Auto", "Cloudy"])
        ])
        try await store.select(id: 0x108, value: "Cloudy")
        let menu = """
        <Menu><Setting><Name>White Balance</Name><ID>0x108</ID><Values>
          <Value><Name>Auto</Name><ID>0x00</ID></Value><Value><Name>Cloudy</Name><ID>0x02</ID></Value>
        </Values></Setting></Menu>
        """
        let client = IntegrationDeviceClient(values: [0x108: Data([0x00])], menu: .success(Data(menu.utf8)))
        let model = makeModel(client: client, pendingStore: store)

        await model.verifyManualConnection()

        let pending = try await store.load().pending
        let calls = await client.recordedCalls()
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(model.deviceState.settings.first?.value, "Cloudy")
        XCTAssertTrue(calls.contains("write:264:02"))
    }

    func testStorageVerificationSumsUsedBytesAcrossBoundedPagesAndLocalizesDetail() async {
        let client = IntegrationDeviceClient(
            storageFileCount: .success(Data([0x02, 0x00])),
            storagePages: [0: .success(storagePage(sizesKB: [22_972])), 1: .success(storagePage(sizesKB: [1_024]))]
        )
        let model = AppModel.testing(client: client)

        await model.refreshDevice()

        let storage = model.rideState.readiness.items.first { $0.kind == .storage }
        XCTAssertEqual(storage?.detail, AppStateMapper.storageDetail(fileCount: 2, usedBytes: 23_996 * 1_024, locale: .current))
        XCTAssertEqual(storage?.isReady, true)
        let storageCalls = await client.recordedCalls().filter { $0.hasPrefix("storage-") }
        XCTAssertEqual(storageCalls, [
            "storage-count", "storage-page:0:000000", "storage-page:1:000100"
        ])
        XCTAssertEqual(
            AppStateMapper.storageDetail(fileCount: 2, usedBytes: 22_972 * 1_024, locale: Locale(identifier: "es")),
            "0,02 GB / 64 GB"
        )
    }

    func testStorageVerificationAcceptsZeroFilesWithoutListingPages() async {
        let client = IntegrationDeviceClient(storageFileCount: .success(Data([0x00])))
        let model = AppModel.testing(client: client)

        await model.refreshDevice()

        let storage = model.rideState.readiness.items.first { $0.kind == .storage }
        XCTAssertEqual(storage?.detail, AppStateMapper.storageDetail(usedBytes: 0, locale: .current))
        XCTAssertEqual(storage?.isReady, true)
        let storageCalls = await client.recordedCalls().filter { $0.hasPrefix("storage-") }
        XCTAssertEqual(storageCalls, ["storage-count"])
    }

    func testStorageVerificationAcceptsOneByteCount() async {
        let client = IntegrationDeviceClient(
            storageFileCount: .success(Data([0x01])),
            storagePages: [0: .success(storagePage(sizesKB: [2_048]))]
        )
        let model = AppModel.testing(client: client)

        await model.refreshDevice()

        XCTAssertEqual(model.rideState.readiness.items.first { $0.kind == .storage }?.detail, AppStateMapper.storageDetail(usedBytes: 2_048 * 1_024, locale: .current))
    }

    func testStorageVerificationFailsClosedForInvalidCountStrideCapAndReadFailure() async {
        let malformed = Data([1, 0, 0])
        let cases: [(Result<Data, Error>, [UInt8: Result<Data, Error>])] = [
            (.success(Data()), [:]),
            (.success(Data([1, 0, 0])), [:]),
            (.failure(IntegrationError.unsupported), [:]),
            (.success(Data([1])), [0: .success(malformed)]),
            (.success(Data([65])), [:]),
            (.success(Data([1])), [0: .failure(IntegrationError.unsupported)])
        ]

        for (count, pages) in cases {
            let client = IntegrationDeviceClient(storageFileCount: count, storagePages: pages)
            let model = AppModel.testing(client: client)
            await model.refreshDevice()

            let storage = model.rideState.readiness.items.first { $0.kind == .storage }
            XCTAssertEqual(storage?.detail, L10n.text("Not checked"))
            XCTAssertEqual(storage?.isReady, false)
            let calls = await client.recordedCalls()
            XCTAssertFalse(calls.contains { $0.hasPrefix("write:") })
        }
    }

    func testDisconnectedConnectionResetsStorageToUnverified() async {
        let client = IntegrationDeviceClient(
            storageFileCount: .success(Data([1])),
            storagePages: [0: .success(storagePage(sizesKB: [1]))]
        )
        let model = AppModel.testing(client: client)
        await model.refreshDevice()
        XCTAssertEqual(model.rideState.readiness.items.first { $0.kind == .storage }?.isReady, true)

        model.repository.cancel()
        await Task.yield()

        let storage = model.rideState.readiness.items.first { $0.kind == .storage }
        XCTAssertEqual(storage?.detail, L10n.text("Not checked"))
        XCTAssertEqual(storage?.isReady, false)
    }

    func testRefreshMapsCompleteLiveMenuIntersectionIntoEditableAndReadOnlyStates() async {
        let menu = """
        <Menu>
          <Setting id="0x000" name="Untrusted title"><Option value="1080P"/><Option value="720P"/></Setting>
          <Setting id="0x004" name="WDR"><Option value="ON"/><Option value="OFF"/></Setting>
          <Setting id="0x005" name="Audio" />
          <Setting id="0x205" name="Format"><Option value="erase"/></Setting>
          <Setting id="0x300" name="Wi-Fi name"><Option value="unsafe"/></Setting>
          <Setting id="0x301" name="Wi-Fi password"><Option value="unsafe"/></Setting>
          <Setting id="0x999" name="Unknown"><Option value="unsafe"/></Setting>
        </Menu>
        """
        let client = IntegrationDeviceClient(values: [
            0x000: Data("1080P".utf8),
            0x004: Data("ON".utf8),
            0x005: Data("ON".utf8)
        ], menu: .success(Data(menu.utf8)))
        let model = AppModel.testing(client: client)

        await model.refreshDevice()

        XCTAssertEqual(model.repository.state, .connected(status: "ready"))
        XCTAssertEqual(model.deviceState.connection, .connected)
        XCTAssertEqual(model.deviceState.settings.map(\.parameterID), [0x000, 0x004, 0x005, 0x205])
        XCTAssertEqual(model.deviceState.settings.map(\.title), [L10n.text("Video resolution"), L10n.text("Wide dynamic range"), L10n.text("Recording audio"), L10n.text("Date format")])
        XCTAssertEqual(model.deviceState.settings.map(\.value), ["1080P", "ON", "ON", ""])
        XCTAssertEqual(model.deviceState.settings.map(\.isEditable), [true, true, false, true])
        XCTAssertEqual(model.deviceState.settings[0].options, ["1080P", "720P"])
        XCTAssertTrue(model.deviceState.settings[2].options.isEmpty)
        XCTAssertEqual(model.deviceState.settingsPhase, .loaded)
        XCTAssertEqual(model.settingsState.deviceSettings, model.deviceState.settings)
        XCTAssertEqual(model.rideState.readiness.items.first(where: { $0.kind == .deviceMode })?.detail, "1080P · WDR ON")
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls, ["status", "storage-count", "menu", "read:0", "read:4", "read:5", "read:517"])
    }

    func testMenuTransferFailureUsesBundledCatalogAndStillReadsSettings() async {
        let client = IntegrationDeviceClient(menu: .failure(IntegrationError.unsupported))
        let model = AppModel.testing(client: client)

        await model.refreshDevice()

        XCTAssertEqual(model.deviceState.settingsPhase, .loaded)
        XCTAssertFalse(model.deviceState.settings.isEmpty)
        let calls = await client.recordedCalls()
        XCTAssertEqual(Array(calls.prefix(3)), ["status", "storage-count", "menu"])
        XCTAssertTrue(calls.contains("read:0"))
        XCTAssertFalse(calls.contains(where: { $0.hasPrefix("write:") }))
    }

    func testPreRideInvokesStorageReadOnlyCommandsOnceWithoutPlaybackWriteOrDownload() async {
        let client = IntegrationDeviceClient(
            storageFileCount: .success(Data([1])),
            storagePages: [0: .success(storagePage(sizesKB: [1]))]
        )
        let model = makeModel(client: client, diagnostics: ScriptedDiagnostics(results: reachableDiagnostics))

        model.startPreRideCheck()
        await waitUntil { model.rideState.preRideCheck == .completed(failures: []) }

        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.filter { $0 == "storage-count" }.count, 1)
        XCTAssertEqual(calls.filter { $0.hasPrefix("storage-page:") }.count, 1)
        XCTAssertFalse(calls.contains { $0.hasPrefix("write:") || $0 == "playback" || $0 == "download" })
        XCTAssertTrue(calls.filter { $0.hasPrefix("storage-page:") }.allSatisfy { $0.hasSuffix(":000000") })
        XCTAssertEqual(model.rideState.readiness.items.first { $0.kind == .storage }?.isReady, true)
    }

    func testSelectionQueuesSettingAndRetiresConfirmationPath() async throws {
        let fixture = try makePendingFixture()
        let store = PendingSettingStore(fileURL: fixture.fileURL)
        let menu = "<Menu><Setting id='0x000'><Option value='1080P'/><Option value='720P'/></Setting></Menu>"
        let client = IntegrationDeviceClient(values: [0: Data("720P".utf8)], menu: .success(Data(menu.utf8)))
        let model = makeModel(client: client, pendingStore: store)
        await model.refreshDevice()

        await model.selectSetting(id: 0, newValue: "1080P")

        XCTAssertNil(model.deviceState.pendingConfirmation)
        XCTAssertEqual(model.deviceState.settings.first?.pendingValue, "1080P")
        let pending = try await store.load().pending
        XCTAssertEqual(pending, [PendingSettingIntent(parameterID: 0, value: "1080P")])
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls, ["status", "storage-count", "menu", "read:0"])
    }

    func testRejectedSelectionLeavesStateAndCountersUnchanged() async {
        let menu = "<Menu><Setting id='0x005'/><Setting id='0x300'><Option value='unsafe'/></Setting></Menu>"
        let client = IntegrationDeviceClient(values: [5: Data("ON".utf8)], menu: .success(Data(menu.utf8)))
        let model = AppModel.testing(client: client)
        await model.refreshDevice()
        let before = model.deviceState
        let callsBefore = await client.recordedCalls()

        await model.selectSetting(id: 5, newValue: "OFF")
        await model.selectSetting(id: SettingPolicy.wifiNameID, newValue: "unsafe")

        XCTAssertEqual(model.deviceState, before)
        let callsAfter = await client.recordedCalls()
        XCTAssertEqual(callsAfter, callsBefore)
    }

    func testConnectionSheetDefaultsToObservedCameraSSIDAndRedactsPasswordOnCancel() async {
        let model = AppModel.testing(client: IntegrationDeviceClient())
        model.presentConnectionSetup()

        XCTAssertEqual(model.connectionSetup.ssid, "Freedconn")
        model.connectionSetup.password = "never-store-me"
        await model.cancelConnectionSetup()

        XCTAssertEqual(model.connectionSetup.password, "")
        XCTAssertFalse(model.connectionSetup.isPresented)
        XCTAssertFalse(String(describing: model.connectionSetup).contains("never-store-me"))
        XCTAssertFalse(String(reflecting: model.connectionSetup).contains("never-store-me"))
    }

    func testInteractiveConnectionSheetDismissalClearsTransientStateAndPreservesSavedPassword() async {
        let store = ScriptedPasswordStore()
        let probe = BlockingModelProbe()
        let model = makeModel(probe: probe, passwordStore: store)
        model.presentConnectionSetup()
        model.connectionSetup.password = "transient-password"
        model.connectionSetup.revealsPassword = true
        model.startManualConnectionVerification()
        await waitUntil {
            let pendingLoads = await store.pendingLoads()
            let probeIsPending = await probe.isPending()
            return pendingLoads == 1 && probeIsPending
        }

        await model.connectionSetupDidDismiss()
        let storeSnapshot = await store.snapshot()

        XCTAssertEqual(model.connectionSetup.password, "")
        XCTAssertFalse(model.connectionSetup.revealsPassword)
        XCTAssertFalse(model.connectionSetup.isPresented)
        XCTAssertEqual(model.connectionSetup.phase, .idle)
        XCTAssertEqual(storeSnapshot.deletes, 0)

        await store.resumeLoad(with: .success("saved-password"))
        await probe.resume()
        await Task.yield()
        XCTAssertEqual(model.connectionSetup.password, "")
        XCTAssertEqual(model.connectionSetup.phase, .idle)
    }

    func testManualVerificationReportsSuccessOnlyAfterProbeSucceeds() async {
        let successful = makeModel(probe: ScriptedModelProbe(.success(())))
        await successful.verifyManualConnection()
        XCTAssertEqual(successful.connectionSetup.phase, .verifiedSuccess)

        let failed = makeModel(probe: ScriptedModelProbe(.failure(IntegrationError.unsupported)))
        await failed.verifyManualConnection()
        guard case .failed = failed.connectionSetup.phase else {
            return XCTFail("Expected failed verification")
        }
    }

    func testCancelledSavedPasswordLoadCannotRepopulateClearedState() async {
        let store = ScriptedPasswordStore()
        let model = makeModel(passwordStore: store)
        model.presentConnectionSetup()
        await waitUntil { await store.pendingLoads() == 1 }

        await model.cancelConnectionSetup()
        await store.resumeLoad(with: .success("saved-password"))
        await Task.yield()

        XCTAssertEqual(model.connectionSetup.password, "")
        XCTAssertFalse(model.connectionSetup.isPresented)
    }

    func testBackgroundCancelsSavedPasswordLoadWithoutRepopulatingClearedState() async {
        let store = ScriptedPasswordStore()
        let model = makeModel(passwordStore: store)
        model.presentConnectionSetup()
        await waitUntil { await store.pendingLoads() == 1 }

        await model.lifecycle.scenePhaseChanged(.background)
        await store.resumeLoad(with: .success("saved-password"))
        await Task.yield()

        XCTAssertEqual(model.connectionSetup.password, "")
        XCTAssertFalse(model.connectionSetup.isPresented)
    }

    func testSavedPasswordLoadPublishesCurrentStoredValue() async {
        let store = ScriptedPasswordStore()
        let model = makeModel(passwordStore: store)

        let load = Task { await model.loadSavedWiFiPassword() }
        await waitUntil { await store.pendingLoads() == 1 }
        await store.resumeLoad(with: .success("saved-password"))
        await load.value

        XCTAssertEqual(model.connectionSetup.password, "saved-password")
    }

    func testSavedPasswordLoadFailureClearsTransientPassword() async {
        let store = ScriptedPasswordStore()
        let model = makeModel(passwordStore: store)
        model.connectionSetup.password = "transient-password"

        let load = Task { await model.loadSavedWiFiPassword() }
        await waitUntil { await store.pendingLoads() == 1 }
        await store.resumeLoad(with: .failure(IntegrationError.unsupported))
        await load.value

        XCTAssertEqual(model.connectionSetup.password, "")
        guard case .failed = model.connectionSetup.phase else {
            return XCTFail("Expected password load failure")
        }
    }

    func testPasswordSaveAndDeleteUseStoreAndClearVisiblePassword() async {
        let store = ScriptedPasswordStore()
        let model = makeModel(passwordStore: store)
        model.connectionSetup.password = "private-password"

        await model.saveWiFiPassword()
        var snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.saved, ["private-password"])

        await model.deleteSavedWiFiPassword()
        snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.deletes, 1)
        XCTAssertEqual(model.connectionSetup.password, "")
    }

    func testPendingLiveAutomationIsConsumedOnceAndRequiresForegroundSetupWhenOffline() async {
        let model = AppModel.testing(client: IntegrationDeviceClient())
        model.destination = .more
        await CameraAutomationCommandStore.shared.enqueue(.openLiveCamera)

        await model.handlePendingAutomation()

        XCTAssertTrue(model.connectionSetup.isPresented)
        XCTAssertEqual(model.destination, .more)
        await model.cancelConnectionSetup()
        await model.handlePendingAutomation()
        XCTAssertFalse(model.connectionSetup.isPresented)
    }

    func testPendingLiveAutomationRoutesToRideOnlyWhenDeviceIsReachable() async {
        let model = AppModel.testing(client: IntegrationDeviceClient())
        await model.refreshDevice()
        model.destination = .more
        await CameraAutomationCommandStore.shared.enqueue(.openLiveCamera)

        await model.handlePendingAutomation()

        XCTAssertEqual(model.destination, .ride)
        XCTAssertFalse(model.connectionSetup.isPresented)
    }

    func testTestingModelKeepsPreviewUnavailableWithoutInjectedTransport() {
        let model = AppModel.testing(client: IntegrationDeviceClient())
        model.startPreview()

        XCTAssertEqual(model.preview.state, .unavailable(LivePreviewCapability.productionUnavailableReason))
        XCTAssertFalse(model.rideState.camera.canCaptureLocally)
        XCTAssertNil(model.rideState.camera.frameJPEG)
        model.stopPreview()
    }

    func testBackgroundLifecycleClearsTransientStateWithoutContactingDevice() async {
        let client = IntegrationDeviceClient()
        let model = AppModel.testing(client: client)
        model.presentConnectionSetup()
        model.connectionSetup.password = "transient-secret"
        model.startPreview()

        await model.lifecycle.scenePhaseChanged(.background)
        await model.lifecycle.scenePhaseChanged(.active)

        XCTAssertEqual(model.connectionSetup.password, "")
        XCTAssertFalse(model.connectionSetup.isPresented)
        XCTAssertEqual(model.repository.state, .disconnected)
        XCTAssertEqual(model.preview.state, .idle)
        XCTAssertEqual(model.bluetoothProbe.state, .cancelled)
        let calls = await client.recordedCalls()
        XCTAssertTrue(calls.isEmpty)
    }

    func testLifecycleNeverAppliesPendingSettingOrContactsDeviceOnForeground() async {
        let menu = "<Menu><Setting id='0x000'><Option value='1080P'/><Option value='720P'/></Setting></Menu>"
        let client = IntegrationDeviceClient(values: [0: Data("720P".utf8)], menu: .success(Data(menu.utf8)))
        let model = AppModel.testing(client: client)
        await model.refreshDevice()
        await model.selectSetting(id: 0, newValue: "1080P")
        let callsBeforeLifecycle = await client.recordedCalls()

        await model.lifecycle.scenePhaseChanged(.background)
        await model.lifecycle.scenePhaseChanged(.active)

        let callsAfterLifecycle = await client.recordedCalls()
        XCTAssertEqual(callsAfterLifecycle, callsBeforeLifecycle)
        XCTAssertFalse(callsAfterLifecycle.contains(where: { $0.hasPrefix("write:") }))
    }

    func testAudioAlertActionAnnouncesOneFixedSanitizedSummary() async {
        let announcer = RecordingFailureAnnouncer()
        let model = makeModel(failureAnnouncer: announcer)

        model.testPreRideAudioAlert()
        await waitUntil { await announcer.snapshot().summaries.count == 1 }

        let snapshot = await announcer.snapshot()
        XCTAssertEqual(snapshot.summaries, [PreRideFailureSummary(failures: [.configuration])])
        XCTAssertEqual(snapshot.cancellations, 0)
        XCTAssertFalse(snapshot.summaries[0].localizedText.contains("192.168.25.1"))
        XCTAssertFalse(snapshot.summaries[0].localizedText.contains("Freedconn"))
    }

    func testPreRideCheckCreatesNoMediaFiles() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PreRideCheckTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = makeModel(mediaDirectory: directory)

        model.startPreRideCheck()
        await waitUntil {
            if case .completed = model.rideState.preRideCheck { return true }
            return false
        }

        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])
    }

    func testProductionSpeechAudioPolicyUsesOutputOnlyA2DPQualityRoute() {
        let policy = PreRideSpeechAudioPolicy.production

        XCTAssertEqual(policy.category, .playback)
        XCTAssertEqual(policy.mode, .spokenAudio)
        XCTAssertEqual(policy.options, [])
        XCTAssertNotEqual(policy.category, .playAndRecord)
        XCTAssertFalse(policy.options.contains(.allowBluetoothHFP))
    }

    func testPreRideTapOwnsOneAutomaticRunAndSuppressesDuplicateTap() async {
        let client = IntegrationDeviceClient()
        let diagnostics = ScriptedDiagnostics(results: reachableDiagnostics, blocks: true)
        let announcer = RecordingFailureAnnouncer()
        let model = makeModel(client: client, diagnostics: diagnostics, failureAnnouncer: announcer)

        model.startPreRideCheck()
        model.startPreRideCheck()
        await waitUntil { await diagnostics.pendingRuns() == 1 }

        XCTAssertEqual(model.rideState.preRideCheck, .running)
        let runsWhileBlocked = await diagnostics.runs()
        XCTAssertEqual(runsWhileBlocked, 1)
        await diagnostics.resumeAll()
        await waitUntil { model.rideState.preRideCheck == .completed(failures: []) }

        let calls = await client.recordedCalls()
        let speech = await announcer.snapshot()
        XCTAssertEqual(calls, ["status", "storage-count", "menu"])
        XCTAssertTrue(speech.summaries.isEmpty)
    }

    func testPreRideCombinedFailureAnnouncesOneSanitizedEnumSummary() async {
        let client = IntegrationDeviceClient(menu: .failure(IntegrationError.unsupported))
        let diagnostics = ScriptedDiagnostics(results: unavailableDiagnostics)
        let announcer = RecordingFailureAnnouncer()
        let model = makeModel(client: client, diagnostics: diagnostics, failureAnnouncer: announcer)

        model.startPreRideCheck()
        await waitUntil {
            model.rideState.preRideCheck == .completed(failures: [.localServices])
        }

        let spoken = await announcer.snapshot().summaries
        XCTAssertEqual(spoken, [PreRideFailureSummary(failures: [.localServices])])
        XCTAssertFalse(spoken[0].localizedText.contains("192.168.25.1"))
        XCTAssertFalse(spoken[0].localizedText.contains("8080"))
        XCTAssertFalse(spoken[0].localizedText.contains("Freedconn"))
        let calls = await client.recordedCalls()
        XCTAssertFalse(calls.contains(where: { $0.hasPrefix("write:") }))
        XCTAssertEqual(model.bluetoothProbe.state, .idle)
        XCTAssertEqual(model.preview.state, .idle)
    }

    func testBackgroundCancelsPreRideAndSpeechWithoutLatePublication() async {
        let diagnostics = ScriptedDiagnostics(results: unavailableDiagnostics, blocks: true)
        let announcer = RecordingFailureAnnouncer()
        let model = makeModel(diagnostics: diagnostics, failureAnnouncer: announcer)
        model.startPreRideCheck()
        await waitUntil { await diagnostics.pendingRuns() == 1 }

        await model.lifecycle.scenePhaseChanged(.background)
        await diagnostics.resumeAll()
        await Task.yield()

        XCTAssertEqual(model.rideState.preRideCheck, .idle)
        let speech = await announcer.snapshot()
        XCTAssertTrue(speech.summaries.isEmpty)
        XCTAssertEqual(speech.cancellations, 1)
    }

    func testInactiveAndActiveDoNotCancelOrStartPreRideWork() async {
        let diagnostics = ScriptedDiagnostics(results: reachableDiagnostics, blocks: true)
        let announcer = RecordingFailureAnnouncer()
        let model = makeModel(diagnostics: diagnostics, failureAnnouncer: announcer)
        model.startPreRideCheck()
        await waitUntil { await diagnostics.pendingRuns() == 1 }

        await model.lifecycle.scenePhaseChanged(.inactive)
        await model.lifecycle.scenePhaseChanged(.active)

        XCTAssertEqual(model.rideState.preRideCheck, .running)
        let runsAfterLifecycle = await diagnostics.runs()
        let speechAfterLifecycle = await announcer.snapshot()
        XCTAssertEqual(runsAfterLifecycle, 1)
        XCTAssertEqual(speechAfterLifecycle.cancellations, 0)
        await diagnostics.resumeAll()
    }

    func testBackgroundRejectsNewPreRideTapUntilActiveWithoutAutoRestarting() async {
        let diagnostics = ScriptedDiagnostics(results: reachableDiagnostics)
        let model = makeModel(diagnostics: diagnostics)

        await model.lifecycle.scenePhaseChanged(.background)
        model.startPreRideCheck()
        await Task.yield()
        XCTAssertEqual(model.rideState.preRideCheck, .idle)
        let backgroundRuns = await diagnostics.runs()
        XCTAssertEqual(backgroundRuns, 0)

        await model.lifecycle.scenePhaseChanged(.active)
        await Task.yield()
        let activeRuns = await diagnostics.runs()
        XCTAssertEqual(activeRuns, 0)
    }

    func testManualDiagnosticsRemainUserStartedAfterAutomaticCheck() async {
        let diagnostics = ScriptedDiagnostics(results: reachableDiagnostics)
        let model = makeModel(diagnostics: diagnostics)

        model.startPreRideCheck()
        await waitUntil { model.rideState.preRideCheck == .completed(failures: []) }
        let automaticItems = model.deviceState.diagnostics
        model.startDiagnostics()
        await waitUntil { await diagnostics.runs() == 2 }

        let runCount = await diagnostics.runs()
        XCTAssertEqual(runCount, 2)
        XCTAssertEqual(model.deviceState.diagnostics, automaticItems)
        XCTAssertEqual(model.bluetoothProbe.state, .idle)
    }

    private var reachableDiagnostics: [DeviceDiagnostic] {
        [
            DeviceDiagnostic(name: "known-1", result: L10n.text("Reachable")),
            DeviceDiagnostic(name: "known-2", result: L10n.text("Reachable"))
        ]
    }

    private var unavailableDiagnostics: [DeviceDiagnostic] {
        [
            DeviceDiagnostic(name: "known-1", result: L10n.text("Unavailable")),
            DeviceDiagnostic(name: "known-2", result: L10n.text("Unavailable"))
        ]
    }

    func testDownloadSurvivesNavigationAndBackgroundAndResumesPreviewOnlyWhenDone() async throws {
        let gate = DownloadGate()
        let mediaDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("R1PlusDownloadNav-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: mediaDirectory) }
        let session = RecordingPreviewSession()
        let client = IntegrationDeviceClient(
            storageFileCount: .success(Data([1])),
            storagePages: [0: .success(storagePage(sizesKB: [1]))],
            downloadHandler: { _, onChunk in
                await gate.enter()
                try onChunk(Data(repeating: 0x41, count: 1024))
            }
        )
        let photoSaver = RecordingPhotoSaver()
        let model = makeModel(
            client: client,
            mediaDirectory: mediaDirectory,
            photoSaver: photoSaver,
            preview: LivePreviewModel(session: session)
        )

        await model.verifyManualConnection()
        await waitUntil { await session.counts().starts == 1 }

        model.destination = .library
        await waitUntil { !model.libraryState.remoteItems.isEmpty && !model.isLibraryLoading }
        let item = try XCTUnwrap(model.libraryState.remoteItems.first)

        model.startIntercomDownload(item)
        await gate.waitUntilEntered()
        XCTAssertEqual(model.libraryDownloads[item.id], .downloading(progress: 0))
        XCTAssertTrue(UIApplication.shared.isIdleTimerDisabled)
        await waitUntil { await client.recordedCalls().contains("download:3:5") }
        let payloadCalls = await client.recordedCalls()
        XCTAssertTrue(payloadCalls.contains("download-payload:0100"))

        // Navigating to Ride while the download is active must not start preview.
        model.destination = .ride
        try await Task.sleep(for: .milliseconds(150))
        let startsWhileDownloading = await session.counts().starts
        XCTAssertEqual(startsWhileDownloading, 1)
        XCTAssertTrue(model.transientMessage == nil)

        // Library actions and refresh are deferred instead of entering playback mode.
        await client.clearCalls()
        model.loadLibrary()
        model.startRefresh()
        model.prepareCamera()
        try await Task.sleep(for: .milliseconds(100))
        let callsDuringDownload = await client.recordedCalls()
        XCTAssertFalse(callsDuringDownload.contains("mode:2"))
        XCTAssertFalse(callsDuringDownload.contains("menu"))
        XCTAssertFalse(callsDuringDownload.contains("status"))
        XCTAssertTrue(model.libraryDownloads[item.id] != nil)

        // Backgrounding keeps the connection and download alive.
        await model.lifecycle.scenePhaseChanged(.background)
        XCTAssertTrue({ if case .connected = model.repository.state { return true } else { return false } }())
        await gate.release()

        await waitUntil {
            model.libraryDownloads[item.id] == nil
                && (try? FileManager.default.contentsOfDirectory(at: mediaDirectory, includingPropertiesForKeys: nil).contains(where: { !$0.lastPathComponent.hasPrefix(".") })) == true
        }

        await model.lifecycle.scenePhaseChanged(.active)
        await waitUntil { await session.counts().starts == 2 }
        let callsAfter = await client.recordedCalls()
        XCTAssertTrue(callsAfter.contains("mode:0"))
        XCTAssertFalse(UIApplication.shared.isIdleTimerDisabled)
        await waitUntil { await photoSaver.urls().count == 1 }
        let savedURLs = await photoSaver.urls()
        XCTAssertTrue(FileManager.default.fileExists(atPath: try XCTUnwrap(savedURLs.first).path))
        await model.preview.cancelAndWait()
    }

    func testLibraryAndDeleteActionsDuringDownloadDoNotTouchTheCard() async throws {
        let gate = DownloadGate()
        let mediaDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("R1PlusDownloadGuard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: mediaDirectory) }
        let client = IntegrationDeviceClient(
            storageFileCount: .success(Data([1])),
            storagePages: [0: .success(storagePage(sizesKB: [1]))],
            downloadHandler: { _, onChunk in
                await gate.enter()
                try onChunk(Data(repeating: 0x42, count: 1024))
            }
        )
        let model = makeModel(client: client, mediaDirectory: mediaDirectory)
        await model.refreshDevice()
        model.destination = .library
        await waitUntil { !model.libraryState.remoteItems.isEmpty && !model.isLibraryLoading }
        let item = try XCTUnwrap(model.libraryState.remoteItems.first)
        model.startIntercomDownload(item)
        await gate.waitUntilEntered()
        await client.clearCalls()

        model.startRemotePlayback(item)
        model.deleteIntercomItem(item)
        model.deleteAllIntercomItems()
        model.formatIntercomCard()
        try await Task.sleep(for: .milliseconds(100))
        let guardCalls = await client.recordedCalls()
        XCTAssertFalse(guardCalls.contains(where: { $0.hasPrefix("download:") || $0 == "mode:2" }))
        XCTAssertEqual(model.libraryActionMessage, L10n.text("Download in progress. Try again when it finishes."))
        await gate.release()
        await waitUntil { model.libraryDownloads[item.id] == nil }
    }

    func testQueuedDownloadCancellationDoesNotBlockOrCorruptActiveDownload() async throws {
        let gate = DownloadGate()
        let mediaDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("R1PlusDownloadQueue-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: mediaDirectory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: mediaDirectory) }
        let page = remoteStoragePage(entries: [
            (0x41, 1, 24, 1, 1, 0, 0, 0, 1),
            (0x41, 2, 24, 1, 2, 0, 0, 0, 1)
        ])
        let client = IntegrationDeviceClient(
            storageFileCount: .success(Data([2, 0])),
            storagePages: [0: .success(page)],
            downloadHandler: { _, onChunk in
                await gate.enter()
                try onChunk(Data(repeating: 0x43, count: 1024))
            }
        )
        let model = makeModel(client: client, mediaDirectory: mediaDirectory)
        await model.refreshDevice()
        model.destination = .library
        await waitUntil { model.libraryState.remoteItems.count == 2 && !model.isLibraryLoading }
        let items = model.libraryState.remoteItems.sorted { $0.listingIndex < $1.listingIndex }
        let first = items[0]
        let second = items[1]

        model.startIntercomDownload(first)
        await gate.waitUntilEntered()
        model.startIntercomDownload(second)
        try await Task.sleep(for: .milliseconds(50))
        model.cancelIntercomDownload(second)
        await gate.release()
        await waitUntil {
            model.libraryDownloads[first.id] == nil
                && model.libraryDownloads[second.id] == nil
                && (try? FileManager.default.contentsOfDirectory(at: mediaDirectory, includingPropertiesForKeys: nil).filter { !$0.lastPathComponent.hasPrefix(".") }.count) == 1
        }
        let calls = await client.recordedCalls()
        XCTAssertEqual(calls.filter { $0 == "download:3:5" }.count, 1)
        XCTAssertTrue(calls.contains("mode:0"))
    }

    private func makeModel(
        client: IntegrationDeviceClient = IntegrationDeviceClient(),
        probe: any LocalNetworkProbing = ScriptedModelProbe(.success(())),
        connectionCoordinator: ConnectionCoordinator? = nil,
        passwordStore: any WiFiPasswordStoring = InMemoryWiFiPasswordStore(),
        diagnostics: any BoundedDiagnosticsRunning = IntegrationDiagnostics(),
        failureAnnouncer: any PreRideFailureAnnouncing = RecordingFailureAnnouncer(),
        mediaDirectory: URL = FileManager.default.temporaryDirectory.appendingPathComponent("R1PlusAppTests-Empty", isDirectory: true),
        photoSaver: (any IntercomVideoPhotoSaving)? = nil,
        pendingStore: PendingSettingStore? = nil,
        preview: LivePreviewModel? = nil,
        pathObserver: any NetworkPathObserving = InactiveNetworkPathObserver(),
        automaticRecoveryPolicy: AutomaticRecoveryPolicy = .resilient,
        automaticRecoverySleep: @escaping AutomaticRecoverySleep = { try await Task.sleep(for: $0) }
    ) -> AppModel {
        return AppModel(
            repository: DeviceRepository(client: client, retryPolicy: .init(maxAttempts: 1, delays: [])),
            connectionCoordinator: connectionCoordinator ?? ConnectionCoordinator(joiner: TestingWiFiJoinerForIntegration(), probe: probe, retryPolicy: .init(maxProbeAttempts: 1, delays: [])),
            preview: preview ?? LivePreviewModel(capability: .unavailable, session: nil),
            bluetoothProbe: BluetoothCapabilityProbe(),
            configurationReader: SafeDeviceConfigurationReader(client: client),
            transactions: SettingTransactionService(client: client, tokenKey: Data("AppModelIntegrationTests".utf8)),
            mediaLibrary: LocalMediaLibrary(directory: mediaDirectory),
            photoSaver: photoSaver,
            diagnostics: diagnostics,
            failureAnnouncer: failureAnnouncer,
            passwordStore: passwordStore,
            pendingSettingStore: pendingStore ?? PendingSettingStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("R1PlusAppTests-Pending-\(UUID().uuidString).json")),
            networkPathObserver: pathObserver,
            automaticRecoveryPolicy: automaticRecoveryPolicy,
            automaticRecoverySleep: automaticRecoverySleep
        )
    }

    private func makePendingFixture() throws -> (directory: URL, fileURL: URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppModelPendingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return (directory, directory.appendingPathComponent("pending-settings.json"))
    }

    private func waitUntil(timeout: Duration = .seconds(1), condition: @escaping () async -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await condition() { return }
            await Task.yield()
        }
        XCTFail("Timed out waiting for asynchronous test state")
    }
}

private actor TestingWiFiJoinerForIntegration: WiFiJoining {
    func join(_ credentials: WiFiNetworkCredentials) async throws {}
    func cancel() async {}
}

private actor CountingWiFiJoiner: WiFiJoining {
    private(set) var received: [WiFiNetworkCredentials] = []
    func join(_ credentials: WiFiNetworkCredentials) async throws { received.append(credentials) }
    func cancel() async {}
    func receivedCount() -> Int { received.count }
}

private struct IntegrationDiagnostics: BoundedDiagnosticsRunning {
    func runKnownEndpoints() async -> [DeviceDiagnostic] { [] }
}
