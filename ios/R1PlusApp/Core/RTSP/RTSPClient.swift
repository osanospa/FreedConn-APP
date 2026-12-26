import Foundation

protocol RTSPControlTransport: Sendable {
    func send(_ request: RTSPRequest) async throws -> RTSPResponse
    func cancel() async
}

struct RTPPortPair: Equatable, Sendable {
    let rtp: UInt16
    let rtcp: UInt16
}

protocol RTPDatagramTransport: Sendable {
    func bind() async throws -> RTPPortPair
    func receive() async throws -> Data
    func cancel() async
}

actor RTSPMJPEGClient {
    static let verifiedURL = URL(string: "rtsp://192.168.25.1:8080/?action=stream")!

    enum State: Equatable, Sendable { case idle, starting, playing, stopping }

    private let control: any RTSPControlTransport
    private let datagrams: any RTPDatagramTransport
    private let url: URL
    private let keepaliveInterval: Duration
    private let debugLog: (@Sendable (String) -> Void)?
    private var state: State = .idle
    private var session: String?
    private var payloadType: UInt8?
    private var transportCancellation: Task<Void, Never>?
    private var keepaliveTask: Task<Void, Never>?
    private var keepaliveEnabled = false
    private var keepaliveInFlight = false

    init(
        control: any RTSPControlTransport,
        datagrams: any RTPDatagramTransport,
        url: URL = verifiedURL,
        keepaliveInterval: Duration = .seconds(4),
        debugLog: (@Sendable (String) -> Void)? = nil
    ) {
        self.control = control
        self.datagrams = datagrams
        self.url = url
        self.keepaliveInterval = keepaliveInterval
        self.debugLog = debugLog
    }

    func currentState() -> State { state }

    func start() async throws {
        guard state == .idle else { throw RTSPError.invalidState }
        transportCancellation = nil
        state = .starting
        do {
            try Task.checkCancellation()
            debugLog?("rtsp options")
            try await send(.options, to: url).requireSuccess()
            debugLog?("rtsp describe")
            let describe = try await send(.describe, to: url, headers: ["Accept": "application/sdp"])
            try describe.requireSuccess()
            debugLog?("rtsp sdp \(describe.body.count)")
            guard let sdp = String(data: describe.body, encoding: .utf8) else { throw RTSPError.invalidResponse }
            let track = try SDPDescription.parse(sdp).mjpegTrack(baseURL: describe.contentBase(requestURL: url))
            let ports = try await datagrams.bind()
            guard ports.rtp &+ 1 == ports.rtcp else { throw RTSPError.unexpectedTransport }
            let transport = "RTP/AVP;unicast;client_port=\(ports.rtp)-\(ports.rtcp)"
            debugLog?("rtsp setup")
            let setup = try await send(.setup, to: track.controlURL, headers: ["Transport": transport])
            try setup.requireSuccess()
            debugLog?("rtsp play")
            guard let sessionHeader = setup.header("session"), let sessionID = sessionHeader.split(separator: ";").first.map(String.init), !sessionID.isEmpty else {
                throw RTSPError.invalidSession
            }
            guard let responseTransport = setup.header("transport") else { throw RTSPError.unexpectedTransport }
            _ = try RTSPTransport.selectUDP(from: responseTransport, expectedClientPorts: ports)
            session = sessionID
            payloadType = track.payloadType
            try await send(.play, to: url, headers: ["Session": sessionID]).requireSuccess()
            debugLog?("rtsp playing")
            try Task.checkCancellation()
            state = .playing
            startKeepalive(sessionID: sessionID)
        } catch {
            debugLog?("rtsp start error \(error)")
            stopKeepaliveTask()
            state = .idle
            session = nil
            payloadType = nil
            await cancelTransports()
            throw error
        }
    }

    func nextFrame(assembler: inout RTPJPEGFrameAssembler, now: @Sendable () -> TimeInterval, exitOnDeadline: Bool = false) async throws -> MJPEGFrame {
        guard state == .playing, let payloadType else { throw RTSPError.invalidState }
        var consecutiveDeadlines = 0
        while true {
            try Task.checkCancellation()
            do {
                let datagram = try await datagrams.receive()
                let packet = try RTPJPEGPacket.parse(datagram, expectedPayloadType: payloadType)
                if let frame = try assembler.ingest(packet, now: now()) { return frame }
            } catch let error as RTPJPEGError {
                switch error {
                case .invalidPacket, .unsupportedPayload, .unsupportedJPEGType, .invalidQuality,
                     .invalidQuantizationTables, .invalidRestartHeader, .invalidFragment,
                     .inconsistentMetadata, .sequenceGap, .awaitingFrameStart, .frameTimedOut,
                     .frameTooLarge:
                    continue
                }
            } catch RTSPError.deadlineExceeded {
                assembler.reset()
                if exitOnDeadline {
                    consecutiveDeadlines += 1
                    if consecutiveDeadlines >= 4 { throw RTSPError.deadlineExceeded }
                }
                continue
            } catch {
                throw error
            }
        }
    }

    private func startKeepalive(sessionID: String) {
        stopKeepaliveTask()
        keepaliveEnabled = true
        let targetURL = url
        let interval = keepaliveInterval
        keepaliveTask = Task { [weak self] in
            while let self, await self.keepaliveShouldRun() {
                do { try await Task.sleep(for: interval) } catch { return }
                guard await self.keepaliveShouldRun() else { return }
                await self.sendKeepalive(sessionID: sessionID, to: targetURL)
            }
        }
    }

    private func keepaliveShouldRun() -> Bool { keepaliveEnabled && !Task.isCancelled }

    private func sendKeepalive(sessionID: String, to targetURL: URL) async {
        guard keepaliveEnabled else { return }
        keepaliveInFlight = true
        defer { keepaliveInFlight = false }
        let request = RTSPRequest(method: .getParameter, url: targetURL, headers: ["Session": sessionID])
        _ = try? await control.send(request)
    }

    private func stopKeepaliveTask() {
        keepaliveEnabled = false
        keepaliveTask?.cancel()
        keepaliveTask = nil
        keepaliveInFlight = false
    }

    private func finishKeepaliveBeforeTeardown() async {
        keepaliveEnabled = false
        guard let task = keepaliveTask else { return }
        if keepaliveInFlight {
            await task.value
        } else {
            task.cancel()
            await task.value
        }
        keepaliveTask = nil
    }

    func stop() async throws {
        await finishKeepaliveBeforeTeardown()
        guard state == .playing else {
            await cancelTransports()
            state = .idle
            return
        }
        state = .stopping
        defer {
            state = .idle
            session = nil
            payloadType = nil
        }
        var teardownError: Error?
        if let session {
            do { try await send(.teardown, to: url, headers: ["Session": session]).requireSuccess() }
            catch { teardownError = error }
        }
        await cancelTransports()
        if let teardownError { throw teardownError }
    }

    func cancel() async {
        stopKeepaliveTask()
        session = nil
        payloadType = nil
        state = .idle
        await cancelTransports()
    }

    private func cancelTransports() async {
        if let transportCancellation {
            await transportCancellation.value
            return
        }
        let control = self.control
        let datagrams = self.datagrams
        let task = Task {
            await control.cancel()
            await datagrams.cancel()
        }
        transportCancellation = task
        await task.value
    }

    private func send(_ method: RTSPMethod, to target: URL, headers: [String: String] = [:]) async throws -> RTSPResponse {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await control.send(RTSPRequest(method: method, url: target, headers: headers))
        } onCancel: {
            Task { await self.cancel() }
        }
    }
}
