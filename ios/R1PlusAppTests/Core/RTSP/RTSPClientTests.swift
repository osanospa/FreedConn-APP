import XCTest
@testable import R1PlusApp

final class RTSPClientTests: XCTestCase {
    func testUsesContentBaseExactUDPTransportPlayAndTeardown() async throws {
        let sdp = "v=0\r\nm=video 0 RTP/AVP 26\r\na=control:trackID=1\r\n"
        let control = ScriptedRTSPControlTransport(responses: [
            .response(200),
            .response(200, headers: ["content-type": "application/sdp", "content-base": "rtsp://camera/base/"] , body: sdp),
            .response(200, headers: ["session": "session-1;timeout=30", "transport": "RTP/AVP/TCP;unicast;interleaved=0-1, RTP/AVP;unicast;client_port=5000-5001;server_port=6970-6971"]),
            .response(200),
            .response(200)
        ])
        let datagrams = ScriptedDatagramTransport(localPorts: .init(rtp: 5000, rtcp: 5001))
        let client = RTSPMJPEGClient(control: control, datagrams: datagrams)

        try await client.start()
        try await client.stop()

        let requests = await control.recordedRequests()
        XCTAssertEqual(requests.map(\.method), [.options, .describe, .setup, .play, .teardown])
        XCTAssertEqual(requests[2].url.absoluteString, "rtsp://camera/base/trackID=1")
        XCTAssertEqual(requests[2].headers["Transport"], "RTP/AVP;unicast;client_port=5000-5001")
        XCTAssertEqual(requests[3].headers["Session"], "session-1")
        let datagramCancellations = await datagrams.cancelCount()
        XCTAssertEqual(datagramCancellations, 1)
    }

    func testRejectsMismatchedUDPTransportWithoutPlay() async throws {
        let control = ScriptedRTSPControlTransport(responses: [
            .response(200),
            .response(200, body: "v=0\r\nm=video 0 RTP/AVP 26\r\na=control:trackID=1\r\n"),
            .response(200, headers: ["session": "session-1", "transport": "RTP/AVP;unicast;client_port=6000-6001;server_port=6970-6971"])
        ])
        let client = RTSPMJPEGClient(control: control, datagrams: ScriptedDatagramTransport(localPorts: .init(rtp: 5000, rtcp: 5001)))
        do { try await client.start(); XCTFail("Expected transport rejection") }
        catch { XCTAssertEqual(error as? RTSPError, .unexpectedTransport) }
        let methods = await control.recordedRequests().map(\.method)
        XCTAssertEqual(methods, [.options, .describe, .setup])
    }

    func testDamagedDatagramsAreDroppedAndPreviewResynchronizes() async throws {
        let packets = [
            Self.packet(sequence: 1, timestamp: 1, offset: 0, marker: false, bytes: [1]),
            Self.packet(sequence: 3, timestamp: 1, offset: 1, marker: true, bytes: [2]),
            Data([0]),
            Self.packet(sequence: 4, timestamp: 2, offset: 0, marker: true, bytes: [0x2b])
        ]
        let control = ScriptedRTSPControlTransport(responses: Self.startResponses)
        let datagrams = ScriptedDatagramTransport(localPorts: .init(rtp: 5000, rtcp: 5001), datagrams: packets)
        let client = RTSPMJPEGClient(control: control, datagrams: datagrams)
        try await client.start()
        var assembler = RTPJPEGFrameAssembler()
        let frame = try await client.nextFrame(assembler: &assembler, now: { 0 })
        XCTAssertEqual(frame.timestamp, 2)
        let receives = await datagrams.receiveCount()
        XCTAssertEqual(receives, 4)
        await client.cancel()
    }

    func testUDPReceiveTimeoutContinuesUntilNextFrame() async throws {
        let jpeg = Data([0xff, 0xd8, 0xff, 0xc0, 0x00, 0x11, 0x08, 0x00, 0x10, 0x00, 0x10, 0x03, 0xff, 0xd9])
        let packet = Self.packet(sequence: 1, timestamp: 9, offset: 0, marker: true, bytes: Array(jpeg))
        let control = ScriptedRTSPControlTransport(responses: Self.startResponses)
        let datagrams = TimeoutThenDatagramTransport(localPorts: .init(rtp: 5000, rtcp: 5001), datagram: packet)
        let client = RTSPMJPEGClient(control: control, datagrams: datagrams)
        try await client.start()
        var assembler = RTPJPEGFrameAssembler()
        let frame = try await client.nextFrame(assembler: &assembler, now: { 0 })
        XCTAssertEqual(frame.jpegData, jpeg)
        await client.cancel()
    }

    func testDoesNotFallbackWhenUDPTransportIsRejected() async throws {
        let control = ScriptedRTSPControlTransport(responses: [
            .response(200),
            .response(200, body: "v=0\r\nm=video 0 RTP/AVP 26\r\na=control:trackID=1\r\n"),
            .response(461)
        ])
        let datagrams = ScriptedDatagramTransport(localPorts: .init(rtp: 5000, rtcp: 5001))
        let client = RTSPMJPEGClient(control: control, datagrams: datagrams)
        do { try await client.start(); XCTFail("Expected UDP rejection") }
        catch { XCTAssertEqual(error as? RTSPError, .udpTransportRejected) }
        let methods = await control.recordedRequests().map(\.method)
        let datagramCancellations = await datagrams.cancelCount()
        XCTAssertEqual(methods, [.options, .describe, .setup])
        XCTAssertEqual(datagramCancellations, 1)
    }

    func testCancellationCancelsBothInjectedTransports() async throws {
        let control = BlockingRTSPControlTransport()
        let datagrams = ScriptedDatagramTransport(localPorts: .init(rtp: 5000, rtcp: 5001))
        let client = RTSPMJPEGClient(control: control, datagrams: datagrams)
        let task = Task { try await client.start() }
        await control.waitUntilRequested()
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        let controlCancellations = await control.cancelCount()
        let datagramCancellations = await datagrams.cancelCount()
        XCTAssertEqual(controlCancellations, 1)
        XCTAssertEqual(datagramCancellations, 1)
    }

    func testNetworkControlTransportUsesOneConnectionForStartAndTeardownThenFreshConnectionForRestart() async throws {
        XCTAssertTrue(NetworkRTSPControlTransport.supportsPersistentControlConnection)
        let first = ControlledRTSPStreamConnection(chunks: Self.sessionResponseChunks(session: "first"))
        let second = ControlledRTSPStreamConnection(chunks: Self.sessionResponseChunks(session: "second"))
        let factory = RTSPConnectionFactorySpy(connections: [first, second])
        let control = NetworkRTSPControlTransport(controlTimeout: 1, connectionFactory: { factory.make() })
        let datagrams = RestartableDatagramTransport(localPorts: .init(rtp: 5000, rtcp: 5001))
        let client = RTSPMJPEGClient(control: control, datagrams: datagrams)

        try await client.start()
        try await client.stop()
        try await client.start()
        try await client.stop()

        XCTAssertEqual(factory.creationCount, 2)
        XCTAssertEqual(first.requestMethods, [.options, .describe, .setup, .play, .teardown])
        XCTAssertEqual(second.requestMethods, [.options, .describe, .setup, .play, .teardown])
        XCTAssertEqual(first.requestCSequences, [1, 2, 3, 4, 5])
        XCTAssertEqual(second.requestCSequences, [1, 2, 3, 4, 5])
        XCTAssertEqual(first.cancelCount, 1)
        XCTAssertEqual(second.cancelCount, 1)
    }

    func testNetworkControlTransportSerializesRequestsAndPreservesPartialAndLeftoverBytes() async throws {
        let first = Self.wireResponse(cSequence: 1)
        let second = Self.wireResponse(cSequence: 2, body: "next")
        let split = first.count / 2
        let connection = ControlledRTSPStreamConnection(chunks: [
            .success((Data(first[..<split]), false)),
            .success((Data(first[split...]) + second, false))
        ])
        let factory = RTSPConnectionFactorySpy(connections: [connection])
        let transport = NetworkRTSPControlTransport(controlTimeout: 1, connectionFactory: { factory.make() })
        let url = try XCTUnwrap(URL(string: "rtsp://camera/live"))

        async let response1 = transport.send(RTSPRequest(method: .options, url: url, headers: [:]))
        async let response2 = transport.send(RTSPRequest(method: .describe, url: url, headers: [:]))
        let responses = try await [response1, response2]

        XCTAssertEqual(responses.map(\.body), [Data(), Data("next".utf8)])
        XCTAssertEqual(connection.requestMethods, [.options, .describe])
        XCTAssertEqual(connection.maximumConcurrentSends, 1)
        XCTAssertEqual(factory.creationCount, 1)
        await transport.cancel()
    }

    func testNetworkControlTransportRejectsCSequenceMismatchAndResetsForNextConnection() async throws {
        let mismatched = ControlledRTSPStreamConnection(chunks: [.success((Self.wireResponse(cSequence: 99), false))])
        let replacement = ControlledRTSPStreamConnection(chunks: [.success((Self.wireResponse(cSequence: 1), false))])
        let factory = RTSPConnectionFactorySpy(connections: [mismatched, replacement])
        let transport = NetworkRTSPControlTransport(controlTimeout: 1, connectionFactory: { factory.make() })
        let url = try XCTUnwrap(URL(string: "rtsp://camera/live"))

        do {
            _ = try await transport.send(RTSPRequest(method: .options, url: url, headers: [:]))
            XCTFail("Expected CSeq mismatch")
        } catch {
            XCTAssertEqual(error as? RTSPError, .invalidCSequence)
        }
        _ = try await transport.send(RTSPRequest(method: .options, url: url, headers: [:]))

        XCTAssertEqual(factory.creationCount, 2)
        XCTAssertEqual(mismatched.cancelCount, 1)
        XCTAssertEqual(replacement.requestCSequences, [1])
        await transport.cancel()
    }

    func testNetworkControlTransportTimeoutAndTaskCancellationResumeOnceAndCancelOnce() async throws {
        let timedOut = ControlledRTSPStreamConnection()
        let cancelled = ControlledRTSPStreamConnection()
        let factory = RTSPConnectionFactorySpy(connections: [timedOut, cancelled])
        let transport = NetworkRTSPControlTransport(controlTimeout: 0.1, connectionFactory: { factory.make() })
        let url = try XCTUnwrap(URL(string: "rtsp://camera/live"))

        do {
            _ = try await transport.send(RTSPRequest(method: .options, url: url, headers: [:]))
            XCTFail("Expected timeout")
        } catch {
            XCTAssertEqual(error as? RTSPError, .deadlineExceeded)
        }
        let task = Task { try await transport.send(RTSPRequest(method: .options, url: url, headers: [:])) }
        await waitUntil { cancelled.receiveCallCount == 1 }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }

        XCTAssertEqual(timedOut.cancelCount, 1)
        XCTAssertEqual(cancelled.cancelCount, 1)
        timedOut.deliver(.success((Self.wireResponse(cSequence: 1), false)))
        cancelled.deliver(.success((Self.wireResponse(cSequence: 1), false)))
        XCTAssertEqual(timedOut.cancelCount, 1)
        XCTAssertEqual(cancelled.cancelCount, 1)
    }

    func testNetworkControlTransportServerResetClearsConnectionAndAllowsFreshSession() async throws {
        let reset = ControlledRTSPStreamConnection(chunks: [.failure(RTSPTestConnectionError.reset)])
        let replacement = ControlledRTSPStreamConnection(chunks: [.success((Self.wireResponse(cSequence: 1), false))])
        let factory = RTSPConnectionFactorySpy(connections: [reset, replacement])
        let transport = NetworkRTSPControlTransport(controlTimeout: 1, connectionFactory: { factory.make() })
        let url = try XCTUnwrap(URL(string: "rtsp://camera/live"))

        do {
            _ = try await transport.send(RTSPRequest(method: .options, url: url, headers: [:]))
            XCTFail("Expected reset")
        } catch {
            XCTAssertEqual(error as? RTSPTestConnectionError, .reset)
        }
        _ = try await transport.send(RTSPRequest(method: .options, url: url, headers: [:]))

        XCTAssertEqual(factory.creationCount, 2)
        XCTAssertEqual(reset.cancelCount, 1)
        XCTAssertEqual(replacement.requestCSequences, [1])
        await transport.cancel()
    }

    private func waitUntil(timeout: TimeInterval = 1, condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            await Task.yield()
        }
        XCTFail("Timed out waiting for condition")
    }

    private static func sessionResponseChunks(session: String) -> [Result<(Data?, Bool), Error>] {
        let sdp = "v=0\r\nm=video 0 RTP/AVP 26\r\na=control:trackID=1\r\n"
        return [
            .success((wireResponse(cSequence: 1), false)),
            .success((wireResponse(cSequence: 2, headers: ["Content-Base": "rtsp://camera/base/"], body: sdp), false)),
            .success((wireResponse(cSequence: 3, headers: ["Session": session, "Transport": "RTP/AVP;unicast;client_port=5000-5001;server_port=6970-6971"]), false)),
            .success((wireResponse(cSequence: 4), false)),
            .success((wireResponse(cSequence: 5), false))
        ]
    }

    private static func wireResponse(cSequence: Int, headers: [String: String] = [:], body: String = "") -> Data {
        var allHeaders = headers
        allHeaders["CSeq"] = String(cSequence)
        allHeaders["Content-Length"] = String(body.utf8.count)
        let lines = allHeaders.keys.sorted().map { "\($0): \(allHeaders[$0]!)" }
        return Data((["RTSP/1.0 200 OK"] + lines + ["", body]).joined(separator: "\r\n").utf8)
    }

    private static let startResponses: [RTSPResponse] = [
        .response(200),
        .response(200, body: "v=0\r\nm=video 0 RTP/AVP 26\r\na=control:trackID=1\r\n"),
        .response(200, headers: ["session": "session-1", "transport": "RTP/AVP;unicast;client_port=5000-5001;server_port=6970-6971"]),
        .response(200)
    ]

    private static func packet(sequence: UInt16, timestamp: UInt32, offset: Int, marker: Bool, bytes: [UInt8]) -> Data {
        var data = Data([0x80, marker ? 0x9a : 0x1a, UInt8(sequence >> 8), UInt8(sequence & 0xff)])
        data.append(contentsOf: [UInt8(timestamp >> 24), UInt8((timestamp >> 16) & 0xff), UInt8((timestamp >> 8) & 0xff), UInt8(timestamp & 0xff), 0, 0, 0, 1])
        data.append(contentsOf: [0, UInt8((offset >> 16) & 0xff), UInt8((offset >> 8) & 0xff), UInt8(offset & 0xff), 1, 50, 2, 2])
        data.append(contentsOf: bytes)
        return data
    }
}

private actor ScriptedRTSPControlTransport: RTSPControlTransport {
    private var responses: [RTSPResponse]
    private var requests: [RTSPRequest] = []
    init(responses: [RTSPResponse]) { self.responses = responses }
    func send(_ request: RTSPRequest) async throws -> RTSPResponse {
        requests.append(request)
        guard !responses.isEmpty else { throw RTSPError.invalidResponse }
        return responses.removeFirst()
    }
    func cancel() async {}
    func recordedRequests() -> [RTSPRequest] { requests }
}

private actor BlockingRTSPControlTransport: RTSPControlTransport {
    private var requested = false
    private var cancelled = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func send(_ request: RTSPRequest) async throws -> RTSPResponse {
        requested = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
        while !Task.isCancelled { await Task.yield() }
        throw CancellationError()
    }
    func cancel() async { cancelled += 1 }
    func waitUntilRequested() async {
        if requested { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func cancelCount() -> Int { cancelled }
}

private actor ScriptedDatagramTransport: RTPDatagramTransport {
    private let local: RTPPortPair
    private var datagrams: [Data]
    private var cancelled = 0
    private var receives = 0
    init(localPorts: RTPPortPair, datagrams: [Data] = []) { local = localPorts; self.datagrams = datagrams }
    func bind() async throws -> RTPPortPair { local }
    func receive() async throws -> Data {
        receives += 1
        guard !datagrams.isEmpty else { throw CancellationError() }
        return datagrams.removeFirst()
    }
    func cancel() async { cancelled += 1 }
    func cancelCount() -> Int { cancelled }
    func receiveCount() -> Int { receives }
}

private actor TimeoutThenDatagramTransport: RTPDatagramTransport {
    private let local: RTPPortPair
    private let datagram: Data
    private var first = true
    init(localPorts: RTPPortPair, datagram: Data) { local = localPorts; self.datagram = datagram }
    func bind() async throws -> RTPPortPair { local }
    func receive() async throws -> Data {
        if first { first = false; throw RTSPError.deadlineExceeded }
        return datagram
    }
    func cancel() async {}
}

private actor RestartableDatagramTransport: RTPDatagramTransport {
    private let local: RTPPortPair
    init(localPorts: RTPPortPair) { local = localPorts }
    func bind() async throws -> RTPPortPair { local }
    func receive() async throws -> Data { throw CancellationError() }
    func cancel() async {}
}

private enum RTSPTestConnectionError: Error, Equatable { case reset }

private final class RTSPConnectionFactorySpy: @unchecked Sendable {
    private let lock = NSLock()
    private var connections: [ControlledRTSPStreamConnection]
    private var creations = 0

    init(connections: [ControlledRTSPStreamConnection]) { self.connections = connections }

    func make() -> any RTSPStreamConnection {
        lock.withLock {
            creations += 1
            return connections.removeFirst()
        }
    }

    var creationCount: Int { lock.withLock { creations } }
}

private final class ControlledRTSPStreamConnection: RTSPStreamConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var handler: ((RTSPStreamConnectionState) -> Void)?
    private var chunks: [Result<(Data?, Bool), Error>]
    private var pendingReceives: [((Data?, Bool, Error?) -> Void)] = []
    private var requests: [Data] = []
    private var cancellations = 0
    private var receives = 0
    private var activeSends = 0
    private var maximumSends = 0

    init(chunks: [Result<(Data?, Bool), Error>] = []) { self.chunks = chunks }

    var stateUpdateHandler: ((RTSPStreamConnectionState) -> Void)? {
        get { lock.withLock { handler } }
        set { lock.withLock { handler = newValue } }
    }

    func start(queue: DispatchQueue) {
        let handler = lock.withLock { self.handler }
        queue.async { handler?(.ready) }
    }

    func send(content: Data, completion: @escaping (Error?) -> Void) {
        lock.withLock {
            requests.append(content)
            activeSends += 1
            maximumSends = max(maximumSends, activeSends)
        }
        completion(nil)
        lock.withLock { activeSends -= 1 }
    }

    func receive(
        minimumIncompleteLength: Int,
        maximumLength: Int,
        completion: @escaping (Data?, Bool, Error?) -> Void
    ) {
        let result: Result<(Data?, Bool), Error>? = lock.withLock {
            receives += 1
            if chunks.isEmpty {
                pendingReceives.append(completion)
                return nil
            }
            return chunks.removeFirst()
        }
        if let result { Self.complete(completion, with: result) }
    }

    func cancel() {
        let handler = lock.withLock { () -> ((RTSPStreamConnectionState) -> Void)? in
            cancellations += 1
            return self.handler
        }
        handler?(.cancelled)
    }

    func deliver(_ result: Result<(Data?, Bool), Error>) {
        let completion: ((Data?, Bool, Error?) -> Void)? = lock.withLock {
            if pendingReceives.isEmpty {
                chunks.append(result)
                return nil
            }
            return pendingReceives.removeFirst()
        }
        if let completion { Self.complete(completion, with: result) }
    }

    var requestMethods: [RTSPMethod] {
        lock.withLock {
            requests.compactMap { data in
                String(data: data, encoding: .utf8)?.split(separator: " ").first.flatMap { RTSPMethod(rawValue: String($0)) }
            }
        }
    }

    var requestCSequences: [Int] {
        lock.withLock {
            requests.compactMap { data in
                String(data: data, encoding: .utf8)?
                    .components(separatedBy: "\r\n")
                    .first(where: { $0.hasPrefix("CSeq:") })?
                    .split(separator: ":", maxSplits: 1).last
                    .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            }
        }
    }

    var cancelCount: Int { lock.withLock { cancellations } }
    var receiveCallCount: Int { lock.withLock { receives } }
    var maximumConcurrentSends: Int { lock.withLock { maximumSends } }

    private static func complete(_ completion: (Data?, Bool, Error?) -> Void, with result: Result<(Data?, Bool), Error>) {
        switch result {
        case .success(let value): completion(value.0, value.1, nil)
        case .failure(let error): completion(nil, false, error)
        }
    }
}

private extension RTSPResponse {
    static func response(_ status: Int, headers: [String: String] = [:], body: String = "") -> RTSPResponse {
        RTSPResponse(statusCode: status, reasonPhrase: "fixture", headers: headers, body: Data(body.utf8))
    }
}
