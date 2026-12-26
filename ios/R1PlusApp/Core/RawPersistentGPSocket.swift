import Darwin
import Foundation

/// Persistent POSIX TCP connection for GPSOCKET sessions that must stay on one
/// socket (notably playback-mode delete operations, mirroring the reference app).
final class RawPersistentGPSocket: @unchecked Sendable {
    private var fd: Int32 = -1

    init(host: String = "192.168.25.1", port: UInt16 = 8081, timeoutSeconds: Int = 5) throws {
        let descriptor = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw NetworkTransportError.connectionFailed }
        var timeout = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            Darwin.close(descriptor)
            throw NetworkTransportError.connectionFailed
        }
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            Darwin.close(descriptor)
            throw NetworkTransportError.connectionFailed
        }
        fd = descriptor
    }

    deinit { close() }

    func exchange(group: UInt8, command: UInt8, payload: Data = Data()) throws -> Data {
        guard fd >= 0 else { throw NetworkTransportError.connectionClosed }
        let request = try GPSocketCodec.encodeRequest(group: group, command: command, payload: payload)
        try writeAll(request)
        let header = try readExactly(12)
        guard header.prefix(8) == GPSocketCodec.magic else { throw GPSocketError.invalidSignature }
        let mode = try header.readUInt16LE(at: 8)
        let replyCommand = GPSocketCommand(group: header[10], command: header[11])
        guard replyCommand == GPSocketCommand(group: group, command: command) else {
            throw GPSocketError.unexpectedCommand
        }
        if mode == GPSocketCodec.errorMode {
            let body = try readExactly(4)
            throw GPSocketError.device(try body.readInt32LE(at: 0))
        }
        guard mode == GPSocketCodec.replyMode else { throw GPSocketError.invalidMode }
        let trailer = try readExactly(2)
        let length = Int(try trailer.readUInt16LE(at: 0))
        guard length <= GPSocketCodec.maximumPayloadLength else { throw GPSocketError.replyTooLarge }
        return try readExactly(length)
    }

    func close() {
        if fd >= 0 {
            Darwin.close(fd)
            fd = -1
        }
    }

    private func writeAll(_ data: Data) throws {
        try data.withUnsafeBytes { raw in
            var offset = 0
            while offset < raw.count {
                let sent = Darwin.send(fd, raw.baseAddress!.advanced(by: offset), raw.count - offset, 0)
                if sent <= 0 { throw NetworkTransportError.connectionClosed }
                offset += sent
            }
        }
    }

    private func readExactly(_ count: Int) throws -> Data {
        if count == 0 { return Data() }
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { raw in
            var offset = 0
            while offset < count {
                let received = Darwin.recv(fd, raw.baseAddress!.advanced(by: offset), count - offset, 0)
                if received <= 0 {
                    if errno == EAGAIN || errno == EWOULDBLOCK { throw NetworkTransportError.timeout }
                    throw NetworkTransportError.connectionClosed
                }
                offset += received
            }
        }
        return data
    }
}
