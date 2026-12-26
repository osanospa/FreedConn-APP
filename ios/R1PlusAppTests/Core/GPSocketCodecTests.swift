import XCTest
@testable import R1PlusApp

private actor StreamingTransportSpy: GPSocketTransport {
    private(set) var singleExchanges = 0
    private(set) var streamedExchanges = 0
    let streamedResponse: Data

    init(streamedResponse: Data) { self.streamedResponse = streamedResponse }

    func exchange(_ request: Data, expected: GPSocketCommand) async throws -> Data {
        singleExchanges += 1
        return Data()
    }

    func exchangeStreamed(_ request: Data, expected: GPSocketCommand) async throws -> Data {
        streamedExchanges += 1
        return streamedResponse
    }

    func counts() -> (single: Int, streamed: Int) { (singleExchanges, streamedExchanges) }
}

final class GPSocketCodecTests: XCTestCase {
    func testEncodesRequestAndDecodesSuccess() throws {
        let encoded = try GPSocketCodec.encodeRequest(group: 0, command: 2)
        XCTAssertEqual(encoded, Data("GPSOCKET".utf8) + Data([1, 0, 0, 2]))

        let payload = Data("<Menu/>".utf8)
        let reply = Data("GPSOCKET".utf8) + Data([2, 0, 0, 2, 7, 0]) + payload
        XCTAssertEqual(try GPSocketCodec.decodeReply(reply, expected: .init(group: 0, command: 2)).payload, payload)
    }

    func testRejectsDeviceErrorsMismatchAndTruncation() throws {
        let error = Data("GPSOCKET".utf8) + Data([3, 0, 4, 0, 249, 255, 255, 255])
        XCTAssertThrowsError(try GPSocketCodec.decodeReply(error, expected: .init(group: 4, command: 0))) {
            XCTAssertEqual($0 as? GPSocketError, .device(-7))
        }
        let success = Data("GPSOCKET".utf8) + Data([2, 0, 0, 3, 1, 0, 120])
        XCTAssertThrowsError(try GPSocketCodec.decodeReply(success.dropLast(), expected: nil))
        XCTAssertThrowsError(try GPSocketCodec.decodeReply(success, expected: .init(group: 4, command: 0)))
    }

    func testStreamAccumulatorJoinsPayloadPacketsUntilEmptyTerminator() throws {
        let command = GPSocketCommand(group: 0, command: 2)
        var accumulator = GPSocketStreamAccumulator(expected: command, maximumPayloadLength: 16)

        XCTAssertNil(try accumulator.append(.init(command: command, payload: Data("<Menu>".utf8))))
        XCTAssertNil(try accumulator.append(.init(command: command, payload: Data("</Menu>".utf8))))
        XCTAssertEqual(try accumulator.append(.init(command: command, payload: Data())), Data("<Menu></Menu>".utf8))
    }

    func testStreamAccumulatorRejectsMismatchedCommand() throws {
        var accumulator = GPSocketStreamAccumulator(expected: .init(group: 0, command: 2), maximumPayloadLength: 16)

        XCTAssertThrowsError(try accumulator.append(.init(command: .init(group: 0, command: 3), payload: Data("x".utf8)))) {
            XCTAssertEqual($0 as? GPSocketError, .unexpectedCommand)
        }
    }

    func testStreamAccumulatorEnforcesTotalPayloadBound() throws {
        let command = GPSocketCommand(group: 0, command: 2)
        var accumulator = GPSocketStreamAccumulator(expected: command, maximumPayloadLength: 3)
        XCTAssertNil(try accumulator.append(.init(command: command, payload: Data([1, 2]))))

        XCTAssertThrowsError(try accumulator.append(.init(command: command, payload: Data([3, 4])))) {
            XCTAssertEqual($0 as? GPSocketError, .replyTooLarge)
        }
    }

    func testMenuRequestUsesBoundedStreamingTransportAPI() async throws {
        let menu = Data("<Menu/>".utf8)
        let transport = StreamingTransportSpy(streamedResponse: menu)
        let client = GPSocketClient(transport: transport)

        let response = try await client.requestMenu()
        XCTAssertEqual(response, menu)
        let counts = await transport.counts()
        XCTAssertEqual(counts.single, 0)
        XCTAssertEqual(counts.streamed, 1)
    }
}
