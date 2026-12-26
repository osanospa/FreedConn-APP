import XCTest
@testable import R1PlusApp

private enum PreviewTestError: Error { case failed }

private actor ControlledPreviewSession: LivePreviewSession {
    private var startContinuations: [CheckedContinuation<Void, Error>?] = []
    private var frameContinuations: [CheckedContinuation<MJPEGFrame, Error>?] = []
    private var stopContinuations: [CheckedContinuation<Void, Never>] = []
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private let delaysStop: Bool

    init(delaysStop: Bool = false) { self.delaysStop = delaysStop }

    func start() async throws {
        startCount += 1
        try await withCheckedThrowingContinuation { startContinuations.append($0) }
    }

    func nextFrame() async throws -> MJPEGFrame {
        try await withCheckedThrowingContinuation { frameContinuations.append($0) }
    }

    func stop() async {
        stopCount += 1
        if delaysStop { await withCheckedContinuation { stopContinuations.append($0) } }
        for index in startContinuations.indices where startContinuations[index] != nil {
            startContinuations[index]?.resume(throwing: CancellationError())
            startContinuations[index] = nil
        }
        for index in frameContinuations.indices where frameContinuations[index] != nil {
            frameContinuations[index]?.resume(throwing: CancellationError())
            frameContinuations[index] = nil
        }
    }

    func resumeStop(at index: Int) { stopContinuations[index].resume() }

    func resumeStart(at index: Int) {
        startContinuations[index]?.resume()
        startContinuations[index] = nil
    }
    func failStart(at index: Int) {
        startContinuations[index]?.resume(throwing: PreviewTestError.failed)
        startContinuations[index] = nil
    }
    func resumeFrame(at index: Int, data: Data) {
        frameContinuations[index]?.resume(returning: MJPEGFrame(jpegData: data, width: 16, height: 8, timestamp: 1))
        frameContinuations[index] = nil
    }
    func counts() -> (starts: Int, stops: Int) { (startCount, stopCount) }
    func pendingStarts() -> Int { startContinuations.count }
    func pendingFrames() -> Int { frameContinuations.count }
    func pendingStops() -> Int { stopContinuations.count }
}

@MainActor
final class LivePreviewModelTests: XCTestCase {
    func testStopAwaitsOwnedSessionAndPreventsStalePublication() async {
        let session = ControlledPreviewSession()
        let model = LivePreviewModel(session: session)
        model.start()
        await waitUntil { await session.pendingStarts() == 1 }
        await session.resumeStart(at: 0)
        await waitUntil { await session.pendingFrames() == 1 }

        await model.stopAndWait()
        await Task.yield()

        XCTAssertEqual(model.state, .stopped)
        let counts = await session.counts()
        XCTAssertEqual(counts.stops, 1)
    }

    func testRepeatedStartWaitsForDelayedOldCleanupBeforeNewSessionPublishes() async {
        let session = ControlledPreviewSession(delaysStop: true)
        let model = LivePreviewModel(session: session)
        model.start()
        await waitUntil { await session.pendingStarts() == 1 }

        model.start()
        await waitUntil { await session.pendingStops() == 1 }
        let firstCounts = await session.counts()
        XCTAssertEqual(firstCounts.starts, 1)

        await session.resumeStop(at: 0)
        await waitUntil { await session.pendingStarts() == 2 }
        await session.resumeStart(at: 1)
        await waitUntil { await session.pendingFrames() == 1 }
        await session.resumeFrame(at: 0, data: Data([7]))
        await waitUntil { model.state == .live(jpegData: Data([7]), width: 16, height: 8) }

        XCTAssertEqual(model.state, .live(jpegData: Data([7]), width: 16, height: 8))
        let cancellation = Task { await model.cancelAndWait() }
        await waitUntil { await session.pendingStops() == 2 }
        await session.resumeStop(at: 1)
        await cancellation.value
    }

    func testBackgroundStyleCancelAndWaitDoesNotReturnBeforeSessionStops() async {
        let session = ControlledPreviewSession(delaysStop: true)
        let model = LivePreviewModel(session: session)
        model.start()
        await waitUntil { await session.pendingStarts() == 1 }
        await session.resumeStart(at: 0)
        await waitUntil { await session.pendingFrames() == 1 }

        let shutdown = Task { await model.cancelAndWait() }
        await waitUntil { await session.pendingStops() == 1 }
        XCTAssertEqual(model.state, .idle)
        XCTAssertFalse(shutdown.isCancelled)

        await session.resumeStop(at: 0)
        await shutdown.value
        let finalCounts = await session.counts()
        XCTAssertEqual(finalCounts.stops, 1)
    }

    func testRepeatedStartSerializesShutdownAndOldFailureCannotReplaceNewState() async {
        let session = ControlledPreviewSession()
        let model = LivePreviewModel(session: session)
        model.start()
        await waitUntil { await session.pendingStarts() == 1 }

        model.start()
        await waitUntil {
            let counts = await session.counts()
            let pendingStarts = await session.pendingStarts()
            return counts.stops == 1 && pendingStarts == 2
        }
        await session.resumeStart(at: 1)
        await waitUntil { await session.pendingFrames() == 1 }
        await session.resumeFrame(at: 0, data: Data([2]))
        await waitUntil {
            if case .live(jpegData: Data([2]), width: 16, height: 8) = model.state { return true }
            return false
        }

        XCTAssertEqual(model.state, .live(jpegData: Data([2]), width: 16, height: 8))
        await model.cancelAndWait()
        let counts = await session.counts()
        XCTAssertEqual(counts.starts, 2)
        XCTAssertEqual(counts.stops, 2)
    }

    private func waitUntil(
        timeout: Duration = .seconds(1),
        condition: @escaping () async -> Bool
    ) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            if await condition() { return }
            await Task.yield()
        }
        XCTFail("Timed out waiting for preview session state")
    }
}
