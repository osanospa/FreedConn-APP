import Darwin
import Foundation

enum RawRTSPProbe {
    static func run(playbackStart: @escaping @Sendable () async -> Void) async -> String {
        await Task.detached {
            var log: [String] = []
            let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return "socket failed" }
            defer { Darwin.close(fd) }
            var tv = timeval(tv_sec: 4, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = UInt16(8080).bigEndian
            inet_pton(AF_INET, "192.168.25.1", &addr.sin_addr)
            let connectResult = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard connectResult == 0 else { return "connect failed errno=\(errno)" }
            log.append("tcp connected")

            func send(_ text: String) -> Bool {
                let data = Data(text.utf8)
                let sent = data.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, data.count, 0) }
                return sent == data.count
            }

            func readResponse() -> (status: String, headers: [String: String], body: Data)? {
                var buffer = Data()
                var headerEnd: Range<Data.Index>?
                var contentLength = 0
                let separator = Data("\r\n\r\n".utf8)
                while true {
                    var chunk = [UInt8](repeating: 0, count: 4096)
                    let count = Darwin.recv(fd, &chunk, chunk.count, 0)
                    if count <= 0 { break }
                    buffer.append(contentsOf: chunk[0..<count])
                    if headerEnd == nil, let range = buffer.range(of: separator) {
                        headerEnd = range
                        let headerText = String(decoding: buffer.subdata(in: 0..<range.lowerBound), as: UTF8.self)
                        for line in headerText.components(separatedBy: "\r\n") {
                            if line.lowercased().hasPrefix("content-length:") {
                                contentLength = Int(line.split(separator: ":").dropFirst().joined().trimmingCharacters(in: .whitespaces)) ?? 0
                            }
                        }
                    }
                    if let range = headerEnd {
                        let bodyCount = buffer.count - range.upperBound
                        if bodyCount >= contentLength { break }
                    }
                }
                guard let range = headerEnd else {
                    let raw = String(decoding: buffer, as: UTF8.self)
                    return raw.isEmpty ? nil : (raw, [:], Data())
                }
                let headerText = String(decoding: buffer.subdata(in: 0..<range.lowerBound), as: UTF8.self)
                var headers: [String: String] = [:]
                let lines = headerText.components(separatedBy: "\r\n")
                for line in lines.dropFirst() {
                    if let colon = line.firstIndex(of: ":") {
                        headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                    }
                }
                let body = buffer.subdata(in: range.upperBound..<buffer.endIndex)
                return (lines.first ?? "", headers, body)
            }

            let base = "rtsp://192.168.25.1:8080/?action=stream"
            if !send("OPTIONS \(base) RTSP/1.0\r\nCSeq: 1\r\n\r\n") { return "options send failed" }
            guard let options = readResponse() else { return "options no response" }
            log.append("options: \(options.status)")

            if !send("DESCRIBE \(base) RTSP/1.0\r\nCSeq: 2\r\nAccept: application/sdp\r\n\r\n") { return "describe send failed" }
            guard let describe = readResponse() else { return "describe no response" }
            log.append("describe: \(describe.status) body=\(describe.body.count)")
            let sdp = String(decoding: describe.body, as: UTF8.self)
            var control = "track1"
            for line in sdp.components(separatedBy: "\r\n") where line.hasPrefix("a=control:") {
                control = String(line.dropFirst("a=control:".count))
            }
            var trackURL = control
            if !control.lowercased().hasPrefix("rtsp://") {
                trackURL = base + "/" + control
            }
            if !send("SETUP \(trackURL) RTSP/1.0\r\nCSeq: 3\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n\r\n") { return log.joined(separator: " | ") + " | setup send failed" }
            guard let setup = readResponse() else { return log.joined(separator: " | ") + " | setup no response" }
            log.append("setup: \(setup.status) transport=\(setup.headers["transport"] ?? "nil")")
            if !setup.status.contains("200") { return log.joined(separator: " | ") }
            let sessionID = (setup.headers["session"] ?? "").split(separator: ";").first.map(String.init) ?? ""
            if !send("PLAY \(base) RTSP/1.0\r\nCSeq: 4\r\nSession: \(sessionID)\r\n\r\n") { return log.joined(separator: " | ") + " | play send failed" }
            guard let play = readResponse() else { return log.joined(separator: " | ") + " | play no response" }
            log.append("play: \(play.status)")
            if !play.status.contains("200") { return log.joined(separator: " | ") }

            await playbackStart()
            log.append("startPlayback sent")
            tv = timeval(tv_sec: 2, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var received = Data()
            let deadline = Date().addingTimeInterval(2.5)
            while Date() < deadline, received.count < 2048 {
                var chunk = [UInt8](repeating: 0, count: 2048)
                let count = Darwin.recv(fd, &chunk, chunk.count, 0)
                if count > 0 {
                    received.append(contentsOf: chunk[0..<count])
                } else if count == 0 {
                    break
                } else if errno != EAGAIN && errno != EWOULDBLOCK {
                    break
                }
            }
            let hex = received.prefix(24).map { String(format: "%02x", $0) }.joined()
            log.append("tcp data bytes=\(received.count) head=\(hex)")
            if !received.isEmpty {
                try? received.write(to: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("probe-tcp.bin"))
            }
            _ = send("TEARDOWN \(base) RTSP/1.0\r\nCSeq: 5\r\nSession: \(sessionID)\r\n\r\n")
            return log.joined(separator: " | ")
        }.value
    }
}
