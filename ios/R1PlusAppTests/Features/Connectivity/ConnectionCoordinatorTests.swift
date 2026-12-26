import XCTest
@testable import R1PlusApp

private enum ConnectionTestError: Error { case unavailable }

private actor ScriptedJoiner: WiFiJoining {
    private var result: Result<Void, Error>
    private(set) var received: [WiFiNetworkCredentials] = []
    private(set) var cancellations = 0

    init(result: Result<Void, Error> = .success(())) { self.result = result }

    func join(_ credentials: WiFiNetworkCredentials) async throws {
        received.append(credentials)
        try result.get()
    }

    func cancel() async { cancellations += 1 }
    func receivedCount() -> Int { received.count }
}

private actor ScriptedProbe: LocalNetworkProbing {
    private var results: [Result<Void, Error>]
    private(set) var attempts = 0

    init(_ results: [Result<Void, Error>]) { self.results = results }

    func probe() async throws {
        attempts += 1
        guard !results.isEmpty else { throw ConnectionTestError.unavailable }
        try results.removeFirst().get()
    }

    func count() -> Int { attempts }
}

private actor SleepRecorder {
    private var values: [Duration] = []
    func sleep(_ duration: Duration) { values.append(duration) }
    func snapshot() -> [Duration] { values }
}

final class ConnectionCoordinatorTests: XCTestCase {
    @MainActor
    func testAutomaticRetriesUseBoundedBackoffAndSuccessStopsFurtherAttempts() async {
        let probe = ScriptedProbe([
            .failure(ConnectionTestError.unavailable),
            .failure(ConnectionTestError.unavailable),
            .success(())
        ])
        let recorder = SleepRecorder()
        let coordinator = ConnectionCoordinator(
            joiner: ScriptedJoiner(),
            probe: probe,
            retryPolicy: .init(maxProbeAttempts: 3, delays: [.milliseconds(300), .seconds(1)]),
            sleep: { await recorder.sleep($0) }
        )

        await coordinator.verifyCurrentNetwork()

        let finalState = coordinator.state
        XCTAssertEqual(finalState, .ready)
        let sleeps = await recorder.snapshot()
        XCTAssertEqual(sleeps, [.milliseconds(300), .seconds(1)])
        let probeCount = await probe.count()
        XCTAssertEqual(probeCount, 3)
    }

    @MainActor
    func testManualVerificationSkipsWiFiJoinAndProbesCurrentNetwork() async {
        let joiner = ScriptedJoiner(result: .failure(ConnectionTestError.unavailable))
        let probe = ScriptedProbe([.success(())])
        let coordinator = ConnectionCoordinator(joiner: joiner, probe: probe)

        await coordinator.verifyCurrentNetwork()

        XCTAssertEqual(coordinator.state, .ready)
        let joinCount = await joiner.receivedCount()
        let probeCount = await probe.count()
        XCTAssertEqual(joinCount, 0)
        XCTAssertEqual(probeCount, 1)
    }

    @MainActor
    func testSequencesAuthorizedJoinAndBoundedProbeRetry() async {
        let joiner = ScriptedJoiner()
        let probe = ScriptedProbe([.failure(ConnectionTestError.unavailable), .success(())])
        var states: [ConnectionCoordinatorState] = []
        let coordinator = ConnectionCoordinator(
            joiner: joiner,
            probe: probe,
            retryPolicy: .init(maxProbeAttempts: 3, delays: [.zero, .zero]),
            sleep: { _ in },
            stateChanged: { states.append($0) }
        )

        await coordinator.prepare(using: .init(ssid: "R1-PLUS", passphrase: "private-passphrase"))

        XCTAssertEqual(coordinator.state, .ready)
        XCTAssertEqual(states, [.joiningWiFi, .probing(attempt: 1), .retrying(nextAttempt: 2), .probing(attempt: 2), .ready])
        let probeCount = await probe.count()
        XCTAssertEqual(probeCount, 2)
    }

    @MainActor
    func testStopsAtRetryBoundWithReadableFailure() async {
        let coordinator = ConnectionCoordinator(
            joiner: ScriptedJoiner(),
            probe: ScriptedProbe(Array(repeating: .failure(ConnectionTestError.unavailable), count: 3)),
            retryPolicy: .init(maxProbeAttempts: 3, delays: [.zero, .zero]),
            sleep: { _ in }
        )

        await coordinator.prepare(using: .init(ssid: "R1-PLUS", passphrase: "secret"))

        XCTAssertEqual(coordinator.state, .failed(message: "R1-Plus is not reachable on its local network."))
    }

    @MainActor
    func testCancelStopsRetryAndDiscardsRuntimeCredentials() async {
        let sleeping = expectation(description: "retry sleep started")
        let joiner = ScriptedJoiner()
        let probe = ScriptedProbe([.failure(ConnectionTestError.unavailable), .success(())])
        let coordinator = ConnectionCoordinator(
            joiner: joiner,
            probe: probe,
            retryPolicy: .init(maxProbeAttempts: 2, delays: [.seconds(30)]),
            sleep: { _ in
                sleeping.fulfill()
                try await Task.sleep(for: .seconds(30))
            }
        )
        let task = Task { await coordinator.prepare(using: .init(ssid: "R1-PLUS", passphrase: "never-log-me")) }
        await fulfillment(of: [sleeping], timeout: 1)

        await coordinator.cancel()
        await task.value

        XCTAssertEqual(coordinator.state, .cancelled)
        XCTAssertNil(coordinator.pendingNetwork)
        let probeCount = await probe.count()
        XCTAssertEqual(probeCount, 1)
    }

    @MainActor
    func testForegroundContinuationResumesProbeWithoutRejoiningWiFi() async {
        let joiner = ScriptedJoiner()
        let probe = ScriptedProbe([.failure(ConnectionTestError.unavailable), .success(())])
        var sleepCalls = 0
        let coordinator = ConnectionCoordinator(
            joiner: joiner,
            probe: probe,
            retryPolicy: .init(maxProbeAttempts: 1, delays: []),
            sleep: { _ in sleepCalls += 1 }
        )

        await coordinator.prepare(using: .init(ssid: "R1-PLUS", passphrase: "secret"))
        XCTAssertEqual(coordinator.state, .failed(message: "R1-Plus is not reachable on its local network."))
        coordinator.markWaitingForForeground(nextAttempt: 1)
        await coordinator.continueInForeground()

        XCTAssertEqual(coordinator.state, .ready)
        let joinedNetworks = await joiner.received
        let probeCount = await probe.count()
        XCTAssertEqual(joinedNetworks.count, 1)
        XCTAssertEqual(probeCount, 2)
        XCTAssertEqual(sleepCalls, 0)
    }

    func testCredentialsNeverRevealPassphraseInDescriptions() {
        let credentials = WiFiNetworkCredentials(ssid: "R1-PLUS", passphrase: "never-log-me")
        XCTAssertFalse(String(describing: credentials).contains("never-log-me"))
        XCTAssertFalse(String(reflecting: credentials).contains("never-log-me"))
        XCTAssertTrue(String(describing: credentials).contains("[REDACTED]"))
    }
}
