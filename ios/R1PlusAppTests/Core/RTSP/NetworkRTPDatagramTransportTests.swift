import XCTest
@testable import R1PlusApp

final class NetworkRTPDatagramTransportTests: XCTestCase {
    func testBindCancelBindResetsConcreteTransportForNewPreviewSession() async throws {
        let transport = NetworkRTPDatagramTransport(allowedPorts: 55_000...60_000, receiveTimeout: 0.1)

        let first = try await transport.bind()
        await transport.cancel()
        let second = try await transport.bind()

        XCTAssertEqual(first.rtcp, first.rtp + 1)
        XCTAssertEqual(second.rtcp, second.rtp + 1)
        do {
            _ = try await transport.receive()
            XCTFail("Expected a bounded receive timeout")
        } catch {
            XCTAssertEqual(error as? RTSPError, .deadlineExceeded)
        }
        await transport.cancel()
    }
}
