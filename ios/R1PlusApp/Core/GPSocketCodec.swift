import Foundation

struct GPSocketCommand: Equatable, Sendable {
    let group: UInt8
    let command: UInt8
}

struct GPSocketReply: Equatable, Sendable {
    let command: GPSocketCommand
    let payload: Data
}

struct GPSocketStreamAccumulator: Sendable {
    private let expected: GPSocketCommand
    private let maximumPayloadLength: Int
    private var payload = Data()
    private var isComplete = false

    init(expected: GPSocketCommand, maximumPayloadLength: Int = GPSocketCodec.maximumPayloadLength) {
        self.expected = expected
        self.maximumPayloadLength = maximumPayloadLength
    }

    mutating func append(_ reply: GPSocketReply) throws -> Data? {
        guard !isComplete else { throw GPSocketError.invalidLength }
        guard reply.command == expected else { throw GPSocketError.unexpectedCommand }
        guard !reply.payload.isEmpty else {
            isComplete = true
            return payload
        }
        guard reply.payload.count <= maximumPayloadLength - payload.count else { throw GPSocketError.replyTooLarge }
        payload.append(reply.payload)
        return nil
    }
}

enum GPSocketError: Error, Equatable, LocalizedError {
    case invalidRequest
    case invalidSignature
    case invalidLength
    case invalidMode
    case unexpectedCommand
    case replyTooLarge
    case device(Int32)

    var errorDescription: String? {
        switch self {
        case .invalidRequest: L10n.text("Invalid GPSOCKET request")
        case .invalidSignature: L10n.text("Invalid GPSOCKET signature")
        case .invalidLength: L10n.text("Invalid GPSOCKET reply length")
        case .invalidMode: L10n.text("Invalid GPSOCKET reply mode")
        case .unexpectedCommand: L10n.text("Unexpected GPSOCKET reply command")
        case .replyTooLarge: L10n.text("GPSOCKET reply exceeds maximum length")
        case let .device(code): L10n.format("Device returned error %d", code)
        }
    }
}

enum GPSocketCodec {
    static let magic = Data("GPSOCKET".utf8)
    static let requestMode: UInt16 = 1
    static let replyMode: UInt16 = 2
    static let errorMode: UInt16 = 3
    static let maximumPayloadLength = 8 * 1_024 * 1_024

    static func encodeRequest(group: UInt8, command: UInt8, payload: Data = Data()) throws -> Data {
        var data = magic
        data.appendUInt16LE(requestMode)
        data.append(group)
        data.append(command)
        data.append(payload)
        return data
    }

    static func decodeReply(_ packet: Data, expected: GPSocketCommand?) throws -> GPSocketReply {
        guard packet.count >= 12 else { throw GPSocketError.invalidLength }
        guard packet.prefix(8) == magic else { throw GPSocketError.invalidSignature }
        let mode = try packet.readUInt16LE(at: 8)
        let command = GPSocketCommand(group: packet[10], command: packet[11])
        if let expected, expected != command { throw GPSocketError.unexpectedCommand }
        if mode == errorMode {
            guard packet.count == 16 else { throw GPSocketError.invalidLength }
            throw GPSocketError.device(try packet.readInt32LE(at: 12))
        }
        guard mode == replyMode else { throw GPSocketError.invalidMode }
        guard packet.count >= 14 else { throw GPSocketError.invalidLength }
        let length = Int(try packet.readUInt16LE(at: 12))
        guard length <= maximumPayloadLength, packet.count == 14 + length else { throw GPSocketError.invalidLength }
        return GPSocketReply(command: command, payload: packet.subdata(in: 14..<packet.count))
    }
}

extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(truncatingIfNeeded: value))
        append(UInt8(truncatingIfNeeded: value >> 8))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        for shift in stride(from: 0, through: 24, by: 8) { append(UInt8(truncatingIfNeeded: value >> UInt32(shift))) }
    }

    func readUInt16LE(at offset: Int) throws -> UInt16 {
        guard offset >= 0, offset + 2 <= count else { throw GPSocketError.invalidLength }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func readUInt32LE(at offset: Int) throws -> UInt32 {
        guard offset >= 0, offset + 4 <= count else { throw GPSocketError.invalidLength }
        return UInt32(self[offset]) | (UInt32(self[offset + 1]) << 8) |
            (UInt32(self[offset + 2]) << 16) | (UInt32(self[offset + 3]) << 24)
    }

    func readInt32LE(at offset: Int) throws -> Int32 {
        Int32(bitPattern: try readUInt32LE(at: offset))
    }
}
