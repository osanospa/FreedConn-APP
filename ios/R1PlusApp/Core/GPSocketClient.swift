import Foundation

protocol DeviceClient: Sendable {
    func request(group: UInt8, command: UInt8, payload: Data) async throws -> Data
    func requestMenu() async throws -> Data
    func download(group: UInt8, command: UInt8, payload: Data, onChunk: @escaping @Sendable (Data) throws -> Void) async throws
}

extension DeviceClient {
    func requestMenu() async throws -> Data {
        try await request(group: 0, command: 2, payload: Data())
    }

    func download(group: UInt8, command: UInt8, payload: Data, onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        let payload = try await request(group: group, command: command, payload: payload)
        if !payload.isEmpty { try onChunk(payload) }
    }
}

actor GPSocketClient: DeviceClient {
    private let transport: any GPSocketTransport

    init(transport: any GPSocketTransport) { self.transport = transport }

    func request(group: UInt8, command: UInt8, payload: Data = Data()) async throws -> Data {
        let request = try GPSocketCodec.encodeRequest(group: group, command: command, payload: payload)
        return try await transport.exchange(request, expected: .init(group: group, command: command))
    }

    func requestMenu() async throws -> Data {
        let command = GPSocketCommand(group: 0, command: 2)
        let request = try GPSocketCodec.encodeRequest(group: command.group, command: command.command)
        return try await transport.exchangeStreamed(request, expected: command)
    }

    func download(group: UInt8, command: UInt8, payload: Data = Data(), onChunk: @escaping @Sendable (Data) throws -> Void) async throws {
        let request = try GPSocketCodec.encodeRequest(group: group, command: command, payload: payload)
        try await transport.exchangeChunked(request, expected: GPSocketCommand(group: group, command: command), onChunk: onChunk)
    }

    /// Performs all playback-mode delete commands on a single persistent TCP
    /// socket, then restores record mode and restarts streaming on that socket.
    func persistentDelete(fileNumbers: [UInt16]) async -> IntercomDeleteOutcome {
        guard !fileNumbers.isEmpty else { return IntercomDeleteOutcome(acknowledged: [], restored: true) }
        var acknowledged: Set<UInt16> = []
        var restored = false
        do {
            let session = try RawPersistentGPSocket()
            defer { session.close() }
            _ = try session.exchange(group: 0, command: 0, payload: Data([2]))
            for fileNum in fileNumbers {
                var payload = Data()
                payload.appendUInt16LE(fileNum)
                for command: UInt8 in [7, 8] {
                    do {
                        _ = try session.exchange(group: 3, command: command, payload: payload)
                        acknowledged.insert(fileNum)
                        break
                    } catch { continue }
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
            let delays: [Duration] = [.milliseconds(300), .milliseconds(700), .seconds(1), .seconds(1.5), .seconds(2)]
            for attempt in 0...delays.count {
                do {
                    _ = try session.exchange(group: 0, command: 0, payload: Data([0]))
                    restored = true
                    break
                } catch {
                    if attempt < delays.count { try? await Task.sleep(for: delays[attempt]) }
                }
            }
            if restored {
                _ = try? session.exchange(group: 0, command: 4, payload: Data())
            }
        } catch {
            // Fall back to restoring through the standard transport below.
        }
        if !restored {
            restored = await restoreRecordModeFallback()
        }
        return IntercomDeleteOutcome(acknowledged: acknowledged, restored: restored)
    }

    private func restoreRecordModeFallback() async -> Bool {
        let command = GPSocketCommand(group: 0, command: 0)
        let request = try? GPSocketCodec.encodeRequest(group: 0, command: 0, payload: Data([0]))
        guard let request else { return false }
        for attempt in 0..<6 {
            do {
                let reply = try await transport.exchange(request, expected: command)
                _ = reply
                return true
            } catch {
                if attempt < 5 { try? await Task.sleep(for: .milliseconds(500)) }
            }
        }
        return false
    }
}
