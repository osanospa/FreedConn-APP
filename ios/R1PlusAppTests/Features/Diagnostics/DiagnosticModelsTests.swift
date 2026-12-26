import XCTest
@testable import R1PlusApp

final class DiagnosticModelsTests: XCTestCase {
    func testAcceptsOnlyKnownDeviceEndpointsAndBoundsSamples() throws {
        XCTAssertNoThrow(try DiagnosticEndpoint(host: "192.168.25.1", port: 8080))
        XCTAssertNoThrow(try DiagnosticEndpoint(host: "192.168.25.1", port: 8081))
        XCTAssertThrowsError(try DiagnosticEndpoint(host: "192.168.25.2", port: 8080))
        XCTAssertThrowsError(try DiagnosticEndpoint(host: "192.168.25.1", port: 80))

        var log = DiagnosticLog(capacity: 2, maximumMessageLength: 12)
        log.append(.init(endpoint: try DiagnosticEndpoint(host: "192.168.25.1", port: 8080), outcome: .success, message: "123456789012345"))
        log.append(.init(endpoint: try DiagnosticEndpoint(host: "192.168.25.1", port: 8081), outcome: .timeout, message: "second"))
        log.append(.init(endpoint: try DiagnosticEndpoint(host: "192.168.25.1", port: 8080), outcome: .cancelled, message: "third"))
        XCTAssertEqual(log.samples.map(\.message), ["second", "third"])
        XCTAssertTrue(log.samples.allSatisfy { $0.message.count <= 12 })
    }

    func testRedactsSecretsBeforeBoundingWithoutLeavingSecretSubstrings() throws {
        let secrets = ["camera-password", "passwd-secret", "pwd-secret", "wifi-psk", "api-token", "basic-credential", "bearer-secret"]
        let message = "password=camera-password&passwd: passwd-secret pwd=\"pwd-secret\" psk=wifi-psk token:api-token Authorization: Basic basic-credential bearer bearer-secret tail"
        var log = DiagnosticLog(capacity: 1, maximumMessageLength: 200)
        log.append(.init(endpoint: try DiagnosticEndpoint(host: "192.168.25.1", port: 8080), outcome: .failure, message: message))
        let stored = try XCTUnwrap(log.samples.first?.message)
        for secret in secrets { XCTAssertFalse(stored.contains(secret), "Leaked \(secret): \(stored)") }
        XCTAssertTrue(stored.localizedCaseInsensitiveContains("[REDACTED]"))
        XCTAssertLessThanOrEqual(stored.count, 200)
    }
}
