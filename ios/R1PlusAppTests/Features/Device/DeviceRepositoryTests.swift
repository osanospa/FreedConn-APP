import XCTest
@testable import R1PlusApp

private actor AttemptClient: DeviceClient {
    private var outcomes: [Result<Data, Error>]
    private(set) var attempts = 0
    init(_ outcomes: [Result<Data, Error>]) { self.outcomes = outcomes }
    func request(group: UInt8, command: UInt8, payload: Data) async throws -> Data {
        attempts += 1
        guard !outcomes.isEmpty else { throw TestError.unexpected }
        return try outcomes.removeFirst().get()
    }
    func count() -> Int { attempts }
}

final class DeviceRepositoryTests: XCTestCase {
    func testRetriesTransientFailureWithinBound() async {
        let client = AttemptClient([.failure(TestError.scripted), .success(Data(text: "ready"))])
        let clock = RetryClock(sleep: { _ in })
        let repository = await MainActor.run { DeviceRepository(client: client, retryPolicy: .init(maxAttempts: 3, delays: [.zero]), clock: clock) }
        await repository.connect()
        let state: DeviceConnectionState = await MainActor.run { repository.state }
        XCTAssertEqual(state, .connected(status: "ready"))
        let count = await client.count()
        XCTAssertEqual(count, 2)
    }

    func testStopsAfterBoundedRetries() async {
        let client = AttemptClient([.failure(TestError.scripted), .failure(TestError.scripted), .failure(TestError.scripted)])
        let repository = await MainActor.run { DeviceRepository(client: client, retryPolicy: .init(maxAttempts: 3, delays: [.zero, .zero]), clock: .init(sleep: { _ in })) }
        await repository.connect()
        let state: DeviceConnectionState = await MainActor.run { repository.state }
        guard case .failed = state else { return XCTFail("Expected failed state") }
        let count = await client.count()
        XCTAssertEqual(count, 3)
    }

    func testCancellationTransitionsToDisconnectedAndStopsRetries() async throws {
        let client = AttemptClient([.failure(TestError.scripted), .failure(TestError.scripted)])
        let started = XCTestExpectation(description: "sleep began")
        let repository = await MainActor.run {
            DeviceRepository(client: client, retryPolicy: .init(maxAttempts: 3, delays: [.seconds(10), .seconds(10)]), clock: .init(sleep: { _ in
                started.fulfill()
                try await Task.sleep(for: .seconds(30))
            }))
        }
        let task = Task { await repository.connect() }
        await fulfillment(of: [started], timeout: 1)
        await MainActor.run { repository.cancel() }
        await task.value
        let state: DeviceConnectionState = await MainActor.run { repository.state }
        XCTAssertEqual(state, .disconnected)
        let count = await client.count()
        XCTAssertEqual(count, 1)
    }

    func testRedactsPasswordLikeStatusFieldsBeforeExposure() async {
        let status = "ready; password=hunter2, pwd = short; psk:shared-key\npasswd=last-secret\nsignal=good"
        let client = AttemptClient([.success(Data(text: status))])
        let repository = await MainActor.run {
            DeviceRepository(client: client, retryPolicy: .init(maxAttempts: 1, delays: []), clock: .init(sleep: { _ in }))
        }

        await repository.connect()

        let state = await MainActor.run { repository.state }
        guard case let .connected(redacted) = state else { return XCTFail("Expected connected state") }
        XCTAssertEqual(redacted, "ready; password=[REDACTED], pwd = [REDACTED]; psk:[REDACTED]\npasswd=[REDACTED]\nsignal=good")
        for secret in ["hunter2", "short", "shared-key", "last-secret"] {
            XCTAssertFalse(redacted.contains(secret))
        }
    }
}
