import Foundation
import XCTest
@testable import R1PlusApp

private final class ControlledProbeConnection: LocalNetworkProbeConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: (@Sendable (LocalNetworkProbeConnectionState) -> Void)?
    private var cancelCount = 0

    var stateUpdateHandler: (@Sendable (LocalNetworkProbeConnectionState) -> Void)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }

    func start(queue: DispatchQueue) {}
    func cancel() { lock.withLock { cancelCount += 1 } }
    func cancellations() -> Int { lock.withLock { cancelCount } }
}

final class LocalNetworkDeviceProbeTests: XCTestCase {
    func testTimeoutCancelsConnectionAndCompletes() async {
        let connection = ControlledProbeConnection()
        let probe = LocalNetworkDeviceProbe(timeout: .milliseconds(10), connectionFactory: { connection })

        do {
            try await probe.probe()
            XCTFail("Expected timeout")
        } catch LocalNetworkProbeError.timeout {
            XCTAssertEqual(connection.cancellations(), 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testTaskCancellationCancelsConnectionAndCompletes() async {
        let connection = ControlledProbeConnection()
        let probe = LocalNetworkDeviceProbe(timeout: .seconds(30), connectionFactory: { connection })
        let task = Task { try await probe.probe() }
        await Task.yield()

        task.cancel()

        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            XCTAssertEqual(connection.cancellations(), 1)
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
