import Foundation
import Network
import Darwin

enum RTSPStreamConnectionState: @unchecked Sendable {
    case ready
    case failed(Error)
    case cancelled
}

protocol RTSPStreamConnection: AnyObject, Sendable {
    var stateUpdateHandler: ((RTSPStreamConnectionState) -> Void)? { get set }
    func start(queue: DispatchQueue)
    func send(content: Data, completion: @escaping (Error?) -> Void)
    func receive(
        minimumIncompleteLength: Int,
        maximumLength: Int,
        completion: @escaping (Data?, Bool, Error?) -> Void
    )
    func cancel()
}

private final class NWRTSPStreamConnection: RTSPStreamConnection, @unchecked Sendable {
    private let connection: NWConnection

    init(host: NWEndpoint.Host, port: NWEndpoint.Port) {
        connection = NWConnection(host: host, port: port, using: .tcp)
    }

    var stateUpdateHandler: ((RTSPStreamConnectionState) -> Void)? {
        get { nil }
        set {
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: newValue?(.ready)
                case .failed(let error): newValue?(.failed(error))
                case .cancelled: newValue?(.cancelled)
                default: break
                }
            }
        }
    }

    func start(queue: DispatchQueue) { connection.start(queue: queue) }

    func send(content: Data, completion: @escaping (Error?) -> Void) {
        connection.send(content: content, completion: .contentProcessed(completion))
    }

    func receive(
        minimumIncompleteLength: Int,
        maximumLength: Int,
        completion: @escaping (Data?, Bool, Error?) -> Void
    ) {
        connection.receive(minimumIncompleteLength: minimumIncompleteLength, maximumLength: maximumLength) {
            data, _, isComplete, error in
            completion(data, isComplete, error)
        }
    }

    func cancel() { connection.cancel() }
}

final actor NetworkRTSPControlTransport: RTSPControlTransport {
    static let supportsPersistentControlConnection = true

    typealias ConnectionFactory = @Sendable () -> any RTSPStreamConnection

    private let controlTimeout: TimeInterval
    private let queue = DispatchQueue(label: "com.gentleai.r1plus.rtsp.control")
    private let connectionFactory: ConnectionFactory
    private var cSequence = 0
    private var connection: (id: UUID, value: any RTSPStreamConnection, isReady: Bool)?
    private var responseBuffer = Data()
    private var activeExchange: RTSPNetworkExchange?
    private var requestInFlight = false
    private var requestWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(
        host: String = "192.168.25.1",
        port: UInt16 = 8080,
        controlTimeout: TimeInterval = 5,
        connectionFactory: ConnectionFactory? = nil
    ) {
        let endpointHost = NWEndpoint.Host(host)
        let endpointPort = NWEndpoint.Port(rawValue: port)!
        self.controlTimeout = max(0.1, controlTimeout)
        self.connectionFactory = connectionFactory ?? {
            NWRTSPStreamConnection(host: endpointHost, port: endpointPort)
        }
    }

    func send(_ request: RTSPRequest) async throws -> RTSPResponse {
        try await acquireRequestSlot()
        defer { releaseRequestSlot() }
        try Task.checkCancellation()

        let current = makeConnectionIfNeeded()
        cSequence += 1
        let requestCSequence = cSequence
        let exchange = RTSPNetworkExchange(
            connection: current.value,
            request: request.serialized(cSequence: requestCSequence),
            expectedCSequence: requestCSequence,
            initialBytes: responseBuffer,
            timeout: controlTimeout,
            queue: queue
        )
        activeExchange = exchange
        let connectionIsReadyNow = self.connection?.isReady ?? current.isReady

        do {
            let result = try await withTaskCancellationHandler {
                try await exchange.run(connectionIsReady: connectionIsReadyNow)
            } onCancel: {
                exchange.fail(CancellationError())
            }
            activeExchange = nil
            responseBuffer = result.leftover
            return result.response
        } catch {
            activeExchange = nil
            resetConnection(id: current.id)
            throw error
        }
    }

    func cancel() async {
        activeExchange?.fail(CancellationError())
        activeExchange = nil
        resetConnection(id: connection?.id)
        let waiters = requestWaiters
        requestWaiters.removeAll()
        for waiter in waiters { waiter.continuation.resume(throwing: CancellationError()) }
    }

    private func makeConnectionIfNeeded() -> (id: UUID, value: any RTSPStreamConnection, isReady: Bool) {
        if let connection { return connection }
        let value = connectionFactory()
        let id = UUID()
        connection = (id, value, false)
        value.stateUpdateHandler = { [weak self, weak value] state in
            guard let self, let value else { return }
            Task { await self.connectionStateChanged(id: id, connection: value, state: state) }
        }
        value.start(queue: queue)
        return (id, value, false)
    }

    private func connectionStateChanged(
        id: UUID,
        connection value: any RTSPStreamConnection,
        state: RTSPStreamConnectionState
    ) {
        guard connection?.id == id else { return }
        switch state {
        case .ready:
            connection = (id, value, true)
            activeExchange?.connectionBecameReady()
        case .failed(let error):
            activeExchange?.fail(error)
            resetConnection(id: id)
        case .cancelled:
            activeExchange?.fail(CancellationError())
            resetConnection(id: id, cancel: false)
        }
    }

    private func resetConnection(id: UUID?, cancel: Bool = true) {
        guard let current = connection, id == nil || current.id == id else { return }
        connection = nil
        responseBuffer.removeAll(keepingCapacity: false)
        cSequence = 0
        current.value.stateUpdateHandler = nil
        if cancel { current.value.cancel() }
    }

    private func acquireRequestSlot() async throws {
        let id = UUID()
        try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if !requestInFlight {
                    requestInFlight = true
                    continuation.resume()
                } else {
                    requestWaiters.append((id, continuation))
                }
            }
        }, onCancel: {
            Task { await self.cancelRequestWaiter(id: id) }
        })
    }

    private func cancelRequestWaiter(id: UUID) {
        guard let index = requestWaiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = requestWaiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }

    private func releaseRequestSlot() {
        if requestWaiters.isEmpty {
            requestInFlight = false
        } else {
            let waiter = requestWaiters.removeFirst()
            waiter.continuation.resume()
        }
    }
}

private final class RTSPNetworkExchange: @unchecked Sendable {
    struct Output {
        let response: RTSPResponse
        let leftover: Data
    }

    private let lock = NSLock()
    private var continuation: CheckedContinuation<Output, Error>?
    private let connection: any RTSPStreamConnection
    private let request: Data
    private let expectedCSequence: Int
    private var bytes: Data
    private let timeout: TimeInterval
    private let queue: DispatchQueue
    private var timeoutWorkItem: DispatchWorkItem?
    private var sendStarted = false
    private var readyBeforeRun = false
    private var terminalResult: Result<Output, Error>?

    init(
        connection: any RTSPStreamConnection,
        request: Data,
        expectedCSequence: Int,
        initialBytes: Data,
        timeout: TimeInterval,
        queue: DispatchQueue
    ) {
        self.connection = connection
        self.request = request
        self.expectedCSequence = expectedCSequence
        bytes = initialBytes
        self.timeout = timeout
        self.queue = queue
    }

    func run(connectionIsReady: Bool) async throws -> Output {
        try await withCheckedThrowingContinuation { continuation in
            var startSend = false
            let action: Result<Output, Error>? = lock.withLock {
                if let terminalResult { return terminalResult }
                self.continuation = continuation
                let work = DispatchWorkItem { [weak self] in self?.fail(RTSPError.deadlineExceeded) }
                timeoutWorkItem = work
                queue.asyncAfter(deadline: .now() + timeout, execute: work)
                startSend = connectionIsReady || readyBeforeRun
                return nil
            }
            if let action { continuation.resume(with: action) }
            else if startSend { startSendIfNeeded() }
        }
    }

    func connectionBecameReady() {
        let shouldStart = lock.withLock { () -> Bool in
            readyBeforeRun = true
            return continuation != nil
        }
        if shouldStart { startSendIfNeeded() }
    }

    private func startSendIfNeeded() {
        let shouldSend = lock.withLock { () -> Bool in
            guard !sendStarted, terminalResult == nil else { return false }
            sendStarted = true
            return true
        }
        guard shouldSend else { return }
        connection.send(content: request) { [weak self] error in
            guard let self else { return }
            if let error {
                self.fail(error)
                return
            }
            do {
                let snapshot = self.lock.withLock { self.bytes }
                if let output = try self.completeResponse(from: snapshot) {
                    self.finish(.success(output))
                } else {
                    self.receive()
                }
            } catch {
                self.fail(error)
            }
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { data, complete, error in
            if let error { self.fail(error); return }
            if let data, !data.isEmpty {
                let snapshot = self.lock.withLock { () -> Data in
                    self.bytes.append(data)
                    return self.bytes
                }
                do {
                    if let output = try self.completeResponse(from: snapshot) {
                        self.finish(.success(output))
                        return
                    }
                } catch {
                    self.fail(error)
                    return
                }
            }
            if complete { self.fail(RTSPError.invalidResponse) }
            else if !self.isFinished { self.receive() }
        }
    }

    private func completeResponse(from data: Data) throws -> Output? {
        guard let boundary = data.range(of: Data("\r\n\r\n".utf8)) else {
            if data.count > RTSPResponse.maximumHeaderBytes { throw RTSPError.responseTooLarge }
            return nil
        }
        guard boundary.lowerBound <= RTSPResponse.maximumHeaderBytes,
              let text = String(data: data[..<boundary.lowerBound], encoding: .utf8) else {
            throw RTSPError.invalidResponse
        }
        var contentLength = 0
        for line in text.components(separatedBy: "\r\n").dropFirst() {
            let pieces = line.split(separator: ":", maxSplits: 1)
            if pieces.count == 2,
               pieces[0].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare("Content-Length") == .orderedSame {
                guard let parsed = Int(pieces[1].trimmingCharacters(in: .whitespaces)),
                      parsed >= 0, parsed <= RTSPResponse.maximumBodyBytes else {
                    throw RTSPError.bodyTooLarge
                }
                contentLength = parsed
            }
        }
        let total = boundary.upperBound + contentLength
        guard data.count >= total else {
            if data.count > RTSPResponse.maximumHeaderBytes + RTSPResponse.maximumBodyBytes {
                throw RTSPError.responseTooLarge
            }
            return nil
        }
        let response = try RTSPResponse.parse(Data(data[..<total]))
        try response.validateCSequence(expectedCSequence)
        return Output(response: response, leftover: Data(data[total...]))
    }

    func fail(_ error: Error) { finish(.failure(error)) }

    private var isFinished: Bool { lock.withLock { terminalResult != nil } }

    private func finish(_ result: Result<Output, Error>) {
        let continuation: CheckedContinuation<Output, Error>? = lock.withLock {
            guard terminalResult == nil else { return nil }
            terminalResult = result
            let continuation = self.continuation
            self.continuation = nil
            timeoutWorkItem?.cancel()
            timeoutWorkItem = nil
            return continuation
        }
        continuation?.resume(with: result)
    }
}

final class NetworkRTPDatagramTransport: RTPDatagramTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.gentleai.r1plus.rtp.datagram")
    private let allowedPorts: ClosedRange<UInt16>
    private let receiveTimeout: TimeInterval
    private var rtpSocket: Int32 = -1
    private var rtcpSocket: Int32 = -1
    private var source: DispatchSourceRead?
    private var buffered: [Data] = []
    private var waiter: CheckedContinuation<Data, Error>?
    private var waiterTimeout: DispatchWorkItem?
    private var cancelled = false

    init(allowedPorts: ClosedRange<UInt16> = 50_000...50_100, receiveTimeout: TimeInterval = 2) {
        self.allowedPorts = allowedPorts
        self.receiveTimeout = max(0.1, receiveTimeout)
    }

    func bind() async throws -> RTPPortPair {
        try lock.withLock {
            guard rtpSocket < 0, source == nil, waiter == nil else { throw RTSPError.invalidState }
            cancelled = false
            buffered.removeAll()
            waiterTimeout?.cancel()
            waiterTimeout = nil
            var candidate = allowedPorts.lowerBound
            if candidate % 2 != 0 { candidate += 1 }
            while candidate < allowedPorts.upperBound {
                let first = Self.makeBoundSocket(port: candidate)
                if first >= 0 {
                    let second = Self.makeBoundSocket(port: candidate + 1)
                    if second >= 0 {
                        rtpSocket = first
                        rtcpSocket = second
                        let source = DispatchSource.makeReadSource(fileDescriptor: first, queue: queue)
                        source.setEventHandler { [weak self] in self?.readAvailableDatagram() }
                        source.setCancelHandler { Darwin.close(first) }
                        self.source = source
                        source.resume()
                        return RTPPortPair(rtp: candidate, rtcp: candidate + 1)
                    }
                    Darwin.close(first)
                }
                candidate += 2
            }
            throw RTSPError.unexpectedTransport
        }
    }

    func receive() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock(); defer { lock.unlock() }
                if cancelled { continuation.resume(throwing: CancellationError()); return }
                if !buffered.isEmpty { continuation.resume(returning: buffered.removeFirst()); return }
                guard waiter == nil, rtpSocket >= 0 else { continuation.resume(throwing: RTSPError.invalidState); return }
                waiter = continuation
                let timeout = DispatchWorkItem { [weak self] in self?.receiveTimedOut() }
                waiterTimeout = timeout
                queue.asyncAfter(deadline: .now() + receiveTimeout, execute: timeout)
            }
        } onCancel: {
            Task { await self.cancel() }
        }
    }

    func cancel() async {
        let cleanup: (CheckedContinuation<Data, Error>?, DispatchSourceRead?, Int32)? = lock.withLock {
            let hasActiveState = !cancelled || rtpSocket >= 0 || rtcpSocket >= 0 || source != nil || waiter != nil
            guard hasActiveState else { return nil }
            cancelled = true
            let waiter = self.waiter
            self.waiter = nil
            waiterTimeout?.cancel()
            waiterTimeout = nil
            buffered.removeAll()
            let source = self.source
            self.source = nil
            let rtcp = rtcpSocket
            rtcpSocket = -1
            rtpSocket = -1
            return (waiter, source, rtcp)
        }
        guard let (waiter, source, rtcp) = cleanup else { return }
        source?.cancel()
        if rtcp >= 0 { Darwin.close(rtcp) }
        waiter?.resume(throwing: CancellationError())
    }

    private func readAvailableDatagram() {
        lock.lock()
        let descriptor = rtpSocket
        lock.unlock()
        guard descriptor >= 0 else { return }
        var bytes = [UInt8](repeating: 0, count: 65_535)
        let count = bytes.withUnsafeMutableBytes { buffer in
            Darwin.recv(descriptor, buffer.baseAddress, buffer.count, 0)
        }
        guard count > 0 else { return }
        let data = Data(bytes.prefix(count))
        lock.lock()
        if let waiter {
            self.waiter = nil
            waiterTimeout?.cancel()
            waiterTimeout = nil
            lock.unlock()
            waiter.resume(returning: data)
        } else {
            if buffered.count == 32 { buffered.removeFirst() }
            buffered.append(data)
            lock.unlock()
        }
    }

    private func receiveTimedOut() {
        lock.lock()
        guard let waiter else { lock.unlock(); return }
        self.waiter = nil
        waiterTimeout = nil
        lock.unlock()
        waiter.resume(throwing: RTSPError.deadlineExceeded)
    }

    private static func makeBoundSocket(port: UInt16) -> Int32 {
        let descriptor = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { return -1 }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: INADDR_ANY)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { Darwin.close(descriptor); return -1 }
        return descriptor
    }
}
