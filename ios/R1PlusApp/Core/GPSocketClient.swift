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
}
