import Foundation
import Network

public enum NetworkPathAvailability: Equatable, Sendable {
    case unsatisfied
    case satisfiedNonWiFi
    case satisfiedWiFi
}

public protocol NetworkPathObserving: Sendable {
    func start(_ updateHandler: @escaping @Sendable (NetworkPathAvailability) -> Void)
    func cancel()
}

public final class NetworkPathObserver: NetworkPathObserving, @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.gentleai.r1plus.network-path")
    private var monitor: NWPathMonitor?

    public init() {}

    public func start(_ updateHandler: @escaping @Sendable (NetworkPathAvailability) -> Void) {
        let nextMonitor = NWPathMonitor()
        nextMonitor.pathUpdateHandler = { path in
            let availability: NetworkPathAvailability
            if path.status != .satisfied {
                availability = .unsatisfied
            } else if path.usesInterfaceType(.wifi) {
                availability = .satisfiedWiFi
            } else {
                availability = .satisfiedNonWiFi
            }
            updateHandler(availability)
        }
        let previous = lock.withLock {
            let previous = monitor
            monitor = nextMonitor
            return previous
        }
        previous?.cancel()
        nextMonitor.start(queue: queue)
    }

    public func cancel() {
        let current = lock.withLock {
            let current = monitor
            monitor = nil
            return current
        }
        current?.pathUpdateHandler = nil
        current?.cancel()
    }
}

final class InactiveNetworkPathObserver: NetworkPathObserving, @unchecked Sendable {
    func start(_ updateHandler: @escaping @Sendable (NetworkPathAvailability) -> Void) {}
    func cancel() {}
}

enum LocalNetworkProbeError: Error {
    case unreachable
    case timeout
}

enum LocalNetworkProbeConnectionState: Sendable {
    case ready
    case failed
    case cancelled
    case waiting
}

protocol LocalNetworkProbeConnection: AnyObject, Sendable {
    var stateUpdateHandler: (@Sendable (LocalNetworkProbeConnectionState) -> Void)? { get set }
    func start(queue: DispatchQueue)
    func cancel()
}

private final class NWLocalNetworkProbeConnection: LocalNetworkProbeConnection, @unchecked Sendable {
    private let connection: NWConnection

    init(host: NWEndpoint.Host, port: NWEndpoint.Port) {
        connection = NWConnection(host: host, port: port, using: .tcp)
    }

    var stateUpdateHandler: (@Sendable (LocalNetworkProbeConnectionState) -> Void)? {
        didSet {
            connection.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready: stateUpdateHandler?(.ready)
                case .failed: stateUpdateHandler?(.failed)
                case .cancelled: stateUpdateHandler?(.cancelled)
                default: stateUpdateHandler?(.waiting)
                }
            }
        }
    }

    func start(queue: DispatchQueue) { connection.start(queue: queue) }
    func cancel() { connection.cancel() }
}

final class LocalNetworkDeviceProbe: LocalNetworkProbing, @unchecked Sendable {
    typealias ConnectionFactory = @Sendable () -> any LocalNetworkProbeConnection

    private let timeout: Duration
    private let connectionFactory: ConnectionFactory
    private let queue = DispatchQueue(label: "com.gentleai.r1plus.local-network-probe")

    init(
        host: String = "192.168.25.1",
        port: UInt16 = 8081,
        timeout: Duration = .seconds(3),
        connectionFactory: ConnectionFactory? = nil
    ) {
        let endpointHost = NWEndpoint.Host(host)
        let endpointPort = NWEndpoint.Port(rawValue: port)!
        self.timeout = timeout
        self.connectionFactory = connectionFactory ?? {
            NWLocalNetworkProbeConnection(host: endpointHost, port: endpointPort)
        }
    }

    func probe() async throws {
        let connection = connectionFactory()
        let completion = ProbeCompletion()
        let timeoutTask = Task {
            do { try await Task.sleep(for: timeout) }
            catch { return }
            if completion.resume(throwing: LocalNetworkProbeError.timeout) {
                connection.cancel()
            }
        }
        defer { timeoutTask.cancel() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion.install(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if completion.resume() { connection.cancel() }
                    case .failed, .cancelled:
                        if completion.resume(throwing: LocalNetworkProbeError.unreachable) { connection.cancel() }
                    case .waiting:
                        break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            if completion.resume(throwing: CancellationError()) {
                connection.cancel()
            }
        }
    }
}

private final class ProbeCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var resultBeforeInstallation: Result<Void, Error>?
    private var hasCompleted = false

    func install(_ continuation: CheckedContinuation<Void, Error>) {
        let pendingResult: Result<Void, Error>? = lock.withLock {
            if let resultBeforeInstallation {
                self.resultBeforeInstallation = nil
                return resultBeforeInstallation
            }
            self.continuation = continuation
            return nil
        }
        if let pendingResult { continuation.resume(with: pendingResult) }
    }

    @discardableResult
    func resume() -> Bool { resume(with: .success(())) }

    @discardableResult
    func resume(throwing error: Error) -> Bool { resume(with: .failure(error)) }

    private func resume(with result: Result<Void, Error>) -> Bool {
        let continuation: CheckedContinuation<Void, Error>? = lock.withLock {
            guard !hasCompleted else { return nil }
            hasCompleted = true
            guard let continuation = self.continuation else {
                resultBeforeInstallation = result
                return nil
            }
            self.continuation = nil
            return continuation
        }
        continuation?.resume(with: result)
        return true
    }
}
