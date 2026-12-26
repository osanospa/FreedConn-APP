import Foundation
import Network

/// Sends one GPSOCKET request and receives its reply while keeping the TCP
/// connection open. Some camera commands (notably Playback Start) expect the
/// control connection to stay alive while media streams.
final class PersistentGPSocketConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.gentleai.r1plus.gpsocket.persistent")

    init(host: String = "192.168.25.1", port: UInt16 = 8081) {
        self.connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
    }

    func exchange(_ request: Data, expected: GPSocketCommand) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let state = PersistentContinuation(continuation)
            connection.stateUpdateHandler = { [weak self] status in
                guard let self else { return }
                switch status {
                case .ready:
                    self.connection.send(content: request, completion: .contentProcessed { error in
                        if error != nil {
                            state.resume(throwing: NetworkTransportError.connectionFailed)
                            self.connection.cancel()
                            return
                        }
                        self.receivePacket(expected: expected, state: state)
                    })
                case .failed:
                    state.resume(throwing: NetworkTransportError.connectionFailed)
                case .cancelled:
                    state.resume(throwing: NetworkTransportError.cancelled)
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func close() {
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    private func receivePacket(expected: GPSocketCommand, state: PersistentContinuation) {
        receiveExactly(12) { [weak self] headerResult in
            guard let self else { return }
            switch headerResult {
            case let .failure(error):
                state.resume(throwing: error)
            case let .success(header):
                do {
                    guard header.prefix(8) == GPSocketCodec.magic else { throw GPSocketError.invalidSignature }
                    let mode = try header.readUInt16LE(at: 8)
                    let trailingLength: Int
                    if mode == GPSocketCodec.replyMode { trailingLength = 2 }
                    else if mode == GPSocketCodec.errorMode { trailingLength = 4 }
                    else { throw GPSocketError.invalidMode }
                    self.receiveExactly(trailingLength) { trailerResult in
                        switch trailerResult {
                        case let .failure(error):
                            state.resume(throwing: error)
                        case let .success(trailer):
                            if mode == GPSocketCodec.errorMode {
                                do {
                                    _ = try GPSocketCodec.decodeReply(header + trailer, expected: expected)
                                    state.resume(throwing: GPSocketError.invalidMode)
                                } catch { state.resume(throwing: error) }
                                return
                            }
                            do {
                                let length = Int(try trailer.readUInt16LE(at: 0))
                                guard length <= GPSocketCodec.maximumPayloadLength else { throw GPSocketError.replyTooLarge }
                                self.receiveExactly(length) { payloadResult in
                                    switch payloadResult {
                                    case let .failure(error):
                                        state.resume(throwing: error)
                                    case let .success(payload):
                                        do {
                                            let reply = try GPSocketCodec.decodeReply(header + trailer + payload, expected: expected)
                                            state.resume(returning: reply.payload)
                                        } catch { state.resume(throwing: error) }
                                    }
                                }
                            } catch { state.resume(throwing: error) }
                        }
                    }
                } catch {
                    state.resume(throwing: error)
                }
            }
        }
    }

    private func receiveExactly(_ count: Int, completion: @escaping (Result<Data, Error>) -> Void) {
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

private final class PersistentContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, Error>?
    init(_ continuation: CheckedContinuation<Data, Error>) { self.continuation = continuation }
    func resume(returning data: Data) { take()?.resume(returning: data) }
    func resume(throwing error: Error) { take()?.resume(throwing: error) }
    private func take() -> CheckedContinuation<Data, Error>? {
        lock.lock(); defer { lock.unlock() }
        let value = continuation
        continuation = nil
        return value
    }
}
