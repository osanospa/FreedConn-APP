import Foundation
import Network

protocol GPSocketTransport: Sendable {
    func exchange(_ request: Data, expected: GPSocketCommand) async throws -> Data
    func exchangeStreamed(_ request: Data, expected: GPSocketCommand) async throws -> Data
    func exchangeChunked(_ request: Data, expected: GPSocketCommand, onChunk: @escaping @Sendable (Data) throws -> Void) async throws
}

extension GPSocketTransport {
    func exchangeStreamed(_ request: Data, expected: GPSocketCommand) async throws -> Data {
        try await exchange(request, expected: expected)
    }

    func exchangeChunked(_ request: Data, expected: GPSocketCommand, onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        let data = try await exchangeStreamed(request, expected: expected)
        if !data.isEmpty { try onChunk(data) }
    }
}

enum NetworkTransportError: Error, Equatable {
    case connectionFailed
    case connectionClosed
    case timeout
    case cancelled
}

final class NetworkGPSocketTransport: GPSocketTransport, @unchecked Sendable {
    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private let timeout: Duration
    private let queue: DispatchQueue

    init(host: String = "192.168.25.1", port: UInt16 = 8081, timeout: Duration = .seconds(5)) {
        self.host = NWEndpoint.Host(host)
        self.port = NWEndpoint.Port(rawValue: port)!
        self.timeout = timeout
        self.queue = DispatchQueue(label: "com.gentleai.r1plus.gpsocket")
    }

    func exchange(_ request: Data, expected: GPSocketCommand) async throws -> Data {
        try await exchange(request, expected: expected, streamed: false)
    }

    func exchangeStreamed(_ request: Data, expected: GPSocketCommand) async throws -> Data {
        try await exchange(request, expected: expected, streamed: true)
    }

    func exchangeChunked(_ request: Data, expected: GPSocketCommand, onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        let activity = ChunkActivityClock()
        let operation = Task {
            try await performChunkedExchange(request, expected: expected) { chunk in
                activity.touch()
                try onChunk(chunk)
            }
        }
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await operation.value }
                group.addTask {
                    while true {
                        try await Task.sleep(for: .seconds(5))
                        if activity.inactiveSeconds() >= 90 {
                            throw NetworkTransportError.timeout
                        }
                    }
                }
                do {
                    _ = try await group.next()
                    group.cancelAll()
                    operation.cancel()
                } catch {
                    group.cancelAll()
                    operation.cancel()
                    throw error
                }
            }
        } onCancel: {
            operation.cancel()
        }
    }

    private func performChunkedExchange(
        _ request: Data,
        expected: GPSocketCommand,
        onChunk: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        let connection = NWConnection(host: host, port: port, using: .tcp)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let state = LockedContinuation<Void>(continuation)
                connection.stateUpdateHandler = { status in
                    switch status {
                    case .ready:
                        connection.send(content: request, completion: .contentProcessed { error in
                            if error != nil {
                                state.resume(throwing: NetworkTransportError.connectionFailed)
                                connection.cancel()
                                return
                            }
                            self.receiveChunks(on: connection, expected: expected, onChunk: onChunk) { result in
                                switch result {
                                case .success: state.resume(returning: ())
                                case let .failure(error): state.resume(throwing: error)
                                }
                                connection.cancel()
                            }
                        })
                    case .failed:
                        state.resume(throwing: NetworkTransportError.connectionFailed)
                    case .cancelled:
                        state.resume(throwing: NetworkTransportError.cancelled)
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private func receiveChunks(
        on connection: NWConnection,
        expected: GPSocketCommand,
        onChunk: @escaping @Sendable (Data) throws -> Void,
        completion: @escaping (Result<Void, Error>) -> Void
    ) {
        receivePacket(on: connection) { result in
            switch result {
            case let .failure(error):
                completion(.failure(error))
            case let .success(packet):
                do {
                    let reply = try GPSocketCodec.decodeReply(packet, expected: expected)
                    if reply.payload.isEmpty {
                        completion(.success(()))
                    } else {
                        try onChunk(reply.payload)
                        self.receiveChunks(on: connection, expected: expected, onChunk: onChunk, completion: completion)
                    }
                } catch {
                    completion(.failure(error))
                }
            }
        }
    }

    private func exchange(_ request: Data, expected: GPSocketCommand, streamed: Bool) async throws -> Data {
        let operation = Task { try await performExchange(request, expected: expected, streamed: streamed) }
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask { try await operation.value }
                group.addTask {
                    try await Task.sleep(for: self.timeout)
                    throw NetworkTransportError.timeout
                }
                do {
                    guard let result = try await group.next() else { throw NetworkTransportError.connectionFailed }
                    group.cancelAll()
                    operation.cancel()
                    return result
                } catch {
                    group.cancelAll()
                    operation.cancel()
                    throw error
                }
            }
        } onCancel: {
            operation.cancel()
        }
    }

    private func performExchange(_ request: Data, expected: GPSocketCommand, streamed: Bool) async throws -> Data {
        let connection = NWConnection(host: host, port: port, using: .tcp)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let state = LockedContinuation<Data>(continuation)
                connection.stateUpdateHandler = { status in
                    switch status {
                    case .ready:
                        connection.send(content: request, completion: .contentProcessed { error in
                            if error != nil {
                                state.resume(throwing: NetworkTransportError.connectionFailed)
                                connection.cancel()
                                return
                            }
                            if streamed {
                                self.receiveStream(on: connection, expected: expected, accumulator: GPSocketStreamAccumulator(expected: expected), state: state)
                            } else {
                                self.receiveSingle(on: connection, expected: expected, state: state)
                            }
                        })
                    case .failed:
                        state.resume(throwing: NetworkTransportError.connectionFailed)
                    case .cancelled:
                        state.resume(throwing: NetworkTransportError.cancelled)
                    default: break
                    }
                }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private func receiveSingle(on connection: NWConnection, expected: GPSocketCommand, state: LockedContinuation<Data>) {
        receivePacket(on: connection) { result in
            switch result {
            case let .failure(error):
                state.resume(throwing: error)
            case let .success(packet):
                do {
                    state.resume(returning: try GPSocketCodec.decodeReply(packet, expected: expected).payload)
                } catch {
                    state.resume(throwing: error)
                }
            }
            connection.cancel()
        }
    }

    private func receiveStream(
        on connection: NWConnection,
        expected: GPSocketCommand,
        accumulator: GPSocketStreamAccumulator,
        state: LockedContinuation<Data>
    ) {
        receivePacket(on: connection) { result in
            switch result {
            case let .failure(error):
                state.resume(throwing: error)
                connection.cancel()
            case let .success(packet):
                do {
                    let reply = try GPSocketCodec.decodeReply(packet, expected: nil)
                    var accumulator = accumulator
                    if let payload = try accumulator.append(reply) {
                        state.resume(returning: payload)
                        connection.cancel()
                    } else {
                        self.receiveStream(on: connection, expected: expected, accumulator: accumulator, state: state)
                    }
                } catch {
                    state.resume(throwing: error)
                    connection.cancel()
                }
            }
        }
    }

    private func receivePacket(on connection: NWConnection, completion: @escaping (Result<Data, Error>) -> Void) {
        receiveExactly(12, on: connection) { headerResult in
            switch headerResult {
            case let .failure(error): completion(.failure(error))
            case let .success(header):
                do {
                    guard header.prefix(8) == GPSocketCodec.magic else { throw GPSocketError.invalidSignature }
                    let mode = try header.readUInt16LE(at: 8)
                    let trailingLength: Int
                    if mode == GPSocketCodec.replyMode { trailingLength = 2 }
                    else if mode == GPSocketCodec.errorMode { trailingLength = 4 }
                    else { throw GPSocketError.invalidMode }
                    self.receiveExactly(trailingLength, on: connection) { trailerResult in
                        switch trailerResult {
                        case let .failure(error): completion(.failure(error))
                        case let .success(trailer):
                            if mode == GPSocketCodec.errorMode {
                                completion(.success(header + trailer))
                                return
                            }
                            do {
                                let length = Int(try trailer.readUInt16LE(at: 0))
                                guard length <= GPSocketCodec.maximumPayloadLength else { throw GPSocketError.replyTooLarge }
                                self.receiveExactly(length, on: connection) { payloadResult in
                                    completion(payloadResult.map { header + trailer + $0 })
                                }
                            } catch {
                                completion(.failure(error))
                            }
                        }
                    }
                } catch {
                    completion(.failure(error))
                }
            }
        }
    }

    private func receiveExactly(_ count: Int, on connection: NWConnection, completion: @escaping (Result<Data, Error>) -> Void) {
        guard count > 0 else { completion(.success(Data())); return }
        connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, isComplete, error in
            if let error { completion(.failure(error)); return }
            guard let data, data.count == count else {
                completion(.failure(isComplete ? NetworkTransportError.connectionClosed : GPSocketError.invalidLength))
                return
            }
            completion(.success(data))
        }
    }
}

private final class ChunkActivityClock: @unchecked Sendable {
    private let lock = NSLock()
    private var lastActivity = Date()

    func touch() {
        lock.lock(); defer { lock.unlock() }
        lastActivity = Date()
    }

    func inactiveSeconds() -> TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(lastActivity)
    }
}

private final class LockedContinuation<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    init(_ continuation: CheckedContinuation<T, Error>) { self.continuation = continuation }
    func resume(returning value: T) { take()?.resume(returning: value) }
    func resume(throwing error: Error) { take()?.resume(throwing: error) }
    private func take() -> CheckedContinuation<T, Error>? {
        lock.lock(); defer { lock.unlock() }
        let value = continuation
        continuation = nil
        return value
    }
}
