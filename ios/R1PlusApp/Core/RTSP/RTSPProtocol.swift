import Foundation

enum RTSPError: Error, Equatable {
    case invalidResponse
    case responseTooLarge
    case bodyTooLarge
    case serverStatus(Int)
    case udpTransportRejected
    case missingMJPEGTrack
    case invalidSession
    case invalidState
    case unexpectedTransport
    case invalidCSequence
    case deadlineExceeded
}

enum RTSPMethod: String, Equatable, Sendable {
    case options = "OPTIONS"
    case describe = "DESCRIBE"
    case setup = "SETUP"
    case play = "PLAY"
    case getParameter = "GET_PARAMETER"
    case teardown = "TEARDOWN"
}

struct RTSPRequest: Equatable, Sendable {
    let method: RTSPMethod
    let url: URL
    let headers: [String: String]

    func serialized(cSequence: Int) -> Data {
        var values = headers
        values["CSeq"] = String(cSequence)
        values["User-Agent"] = values["User-Agent"] ?? "R1PlusApp/1.0"
        let lines = values.keys.sorted().map { "\($0): \(values[$0]!)" }
        return Data((["\(method.rawValue) \(url.absoluteString) RTSP/1.0"] + lines + ["", ""]).joined(separator: "\r\n").utf8)
    }
}

struct RTSPResponse: Equatable, Sendable {
    static let maximumHeaderBytes = 16 * 1024
    static let maximumBodyBytes = 256 * 1024

    let statusCode: Int
    let reasonPhrase: String
    let headers: [String: String]
    let body: Data

    init(statusCode: Int, reasonPhrase: String, headers: [String: String] = [:], body: Data = Data()) {
        self.statusCode = statusCode
        self.reasonPhrase = reasonPhrase
        self.headers = Dictionary(uniqueKeysWithValues: headers.map { ($0.key.lowercased(), $0.value) })
        self.body = body
    }

    static func parse(_ data: Data) throws -> RTSPResponse {
        guard data.count <= maximumHeaderBytes + maximumBodyBytes,
              let boundary = data.range(of: Data("\r\n\r\n".utf8)) else { throw RTSPError.invalidResponse }
        guard boundary.lowerBound <= maximumHeaderBytes else { throw RTSPError.responseTooLarge }
        let headerData = data[..<boundary.lowerBound]
        guard let text = String(data: headerData, encoding: .utf8) else { throw RTSPError.invalidResponse }
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { throw RTSPError.invalidResponse }
        let status = lines.removeFirst().split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard status.count >= 2, status[0] == "RTSP/1.0", let code = Int(status[1]) else { throw RTSPError.invalidResponse }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw RTSPError.invalidResponse }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, headers[key] == nil else { throw RTSPError.invalidResponse }
            headers[key] = value
        }
        let body = Data(data[boundary.upperBound...])
        guard body.count <= maximumBodyBytes else { throw RTSPError.bodyTooLarge }
        if let value = headers["content-length"] {
            guard let length = Int(value), length >= 0, length == body.count else { throw RTSPError.invalidResponse }
        }
        return RTSPResponse(statusCode: code, reasonPhrase: status.count == 3 ? String(status[2]) : "", headers: headers, body: body)
    }

    func header(_ name: String) -> String? { headers[name.lowercased()] }

    func validateCSequence(_ expected: Int) throws {
        guard let value = header("cseq"), Int(value.trimmingCharacters(in: .whitespaces)) == expected else {
            throw RTSPError.invalidCSequence
        }
    }

    func contentBase(requestURL: URL) -> URL {
        if let value = header("content-base"), let url = URL(string: value, relativeTo: requestURL)?.absoluteURL { return url }
        if let value = header("content-location"), let url = URL(string: value, relativeTo: requestURL)?.absoluteURL { return url }
        return requestURL
    }

    func requireSuccess() throws {
        guard statusCode == 200 else {
            if statusCode == 461 { throw RTSPError.udpTransportRejected }
            throw RTSPError.serverStatus(statusCode)
        }
    }
}

struct RTSPTransport: Equatable, Sendable {
    let serverPorts: RTPPortPair

    static func selectUDP(from header: String, expectedClientPorts: RTPPortPair) throws -> RTSPTransport {
        let selected: RTPPortPair?
        do {
            selected = try header.split(separator: ",").compactMap { alternative -> RTPPortPair? in
                let fields = alternative.split(separator: ";", omittingEmptySubsequences: true).map {
                    $0.trimmingCharacters(in: .whitespaces)
                }
                guard let profile = fields.first, profile.caseInsensitiveCompare("RTP/AVP") == .orderedSame else { return nil }
                let lowered = Set(fields.dropFirst().map { $0.lowercased() })
                guard lowered.contains("unicast"), !lowered.contains("multicast") else { return nil }
                var parameters: [String: String] = [:]
                for field in fields.dropFirst() {
                    guard let equals = field.firstIndex(of: "=") else { continue }
                    let key = String(field[..<equals]).lowercased()
                    guard parameters[key] == nil else { throw RTSPError.unexpectedTransport }
                    parameters[key] = String(field[field.index(after: equals)...])
                }
                guard parameters["interleaved"] == nil,
                      parsePorts(parameters["client_port"]) == expectedClientPorts,
                      let server = parsePorts(parameters["server_port"]),
                      server.rtp > 0, server.rtcp > 0 else { return nil }
                return server
            }.first
        } catch {
            throw RTSPError.unexpectedTransport
        }
        guard let selected else { throw RTSPError.unexpectedTransport }
        return RTSPTransport(serverPorts: selected)
    }

    private static func parsePorts(_ value: String?) -> RTPPortPair? {
        guard let parts = value?.split(separator: "-", omittingEmptySubsequences: false), parts.count == 2,
              let first = UInt16(parts[0]), let second = UInt16(parts[1]), first &+ 1 == second else { return nil }
        return RTPPortPair(rtp: first, rtcp: second)
    }
}

struct MJPEGTrack: Equatable, Sendable {
    let payloadType: UInt8
    let controlURL: URL
}

struct SDPDescription: Equatable, Sendable {
    private struct Media: Equatable, Sendable {
        var kind: String
        var payloads: [UInt8]
        var mappings: [UInt8: String] = [:]
        var control: String?
    }
    private let media: [Media]

    static func parse(_ text: String) -> SDPDescription {
        var media: [Media] = []
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("m=") {
                let fields = line.dropFirst(2).split(separator: " ")
                let payloads = fields.dropFirst(3).compactMap { UInt8($0) }
                if let kind = fields.first { media.append(Media(kind: String(kind), payloads: payloads)) }
            } else if line.hasPrefix("a=rtpmap:"), !media.isEmpty {
                let fields = line.dropFirst("a=rtpmap:".count).split(separator: " ", maxSplits: 1)
                if fields.count == 2, let payload = UInt8(fields[0]) {
                    media[media.count - 1].mappings[payload] = fields[1].split(separator: "/").first.map(String.init)
                }
            } else if line.hasPrefix("a=control:"), !media.isEmpty {
                media[media.count - 1].control = String(line.dropFirst("a=control:".count))
            }
        }
        return SDPDescription(media: media)
    }

    func mjpegTrack(baseURL: URL) throws -> MJPEGTrack {
        for item in media where item.kind.caseInsensitiveCompare("video") == .orderedSame {
            if let payload = item.payloads.first(where: { $0 == 26 || item.mappings[$0]?.caseInsensitiveCompare("JPEG") == .orderedSame }),
               let control = item.control,
               let url = Self.resolve(control: control, baseURL: baseURL) {
                return MJPEGTrack(payloadType: payload, controlURL: url)
            }
        }
        throw RTSPError.missingMJPEGTrack
    }

    private static func resolve(control: String, baseURL: URL) -> URL? {
        if control.lowercased().hasPrefix("rtsp://") { return URL(string: control) }
        guard control != "*", var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        if let query = components.percentEncodedQuery, query.hasSuffix("/") {
            components.percentEncodedQuery = query + control
            return components.url
        }
        let basePath = components.path
        components.path = basePath.hasSuffix("/") ? basePath + control : (basePath as NSString).deletingLastPathComponent + "/" + control
        components.query = nil
        return components.url
    }
}
