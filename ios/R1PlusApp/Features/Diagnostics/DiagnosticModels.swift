import Foundation

enum DiagnosticError: Error, Equatable {
    case unknownEndpoint
}

struct DiagnosticEndpoint: Equatable, Hashable, Sendable, CustomStringConvertible {
    static let deviceHost = "192.168.25.1"
    static let knownPorts: Set<UInt16> = [8080, 8081]

    let host: String
    let port: UInt16

    init(host: String, port: UInt16) throws {
        guard host == Self.deviceHost, Self.knownPorts.contains(port) else { throw DiagnosticError.unknownEndpoint }
        self.host = host
        self.port = port
    }

    var description: String { "\(host):\(port)" }
}

enum DiagnosticOutcome: String, Equatable, Sendable {
    case success
    case timeout
    case cancelled
    case failure
}

struct DiagnosticSample: Equatable, Sendable {
    let endpoint: DiagnosticEndpoint
    let outcome: DiagnosticOutcome
    let message: String
    let timestamp: Date

    init(endpoint: DiagnosticEndpoint, outcome: DiagnosticOutcome, message: String, timestamp: Date = Date()) {
        self.endpoint = endpoint
        self.outcome = outcome
        self.message = message
        self.timestamp = timestamp
    }
}

struct DiagnosticLog: Equatable, Sendable {
    private(set) var samples: [DiagnosticSample] = []
    let capacity: Int
    let maximumMessageLength: Int

    init(capacity: Int = 100, maximumMessageLength: Int = 256) {
        self.capacity = max(1, min(capacity, 1_000))
        self.maximumMessageLength = max(1, min(maximumMessageLength, 1_024))
    }

    mutating func append(_ sample: DiagnosticSample) {
        let redacted = Self.redact(sample.message)
        let bounded = DiagnosticSample(
            endpoint: sample.endpoint,
            outcome: sample.outcome,
            message: String(redacted.prefix(maximumMessageLength)),
            timestamp: sample.timestamp
        )
        samples.append(bounded)
        if samples.count > capacity { samples.removeFirst(samples.count - capacity) }
    }

    private static func redact(_ message: String) -> String {
        var result = message
        let patterns = [
            #"(?i)\b(password|passwd|pwd|psk|token)\b\s*[:=]\s*(\"[^\"]*\"|'[^']*'|[^\s&;,]+)"#,
            #"(?i)\bauthorization\b\s*[:=]\s*(basic|bearer)?\s*[^\s&;,]+"#,
            #"(?i)\bbearer\b\s+[^\s&;,]+"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1=[REDACTED]")
        }
        return result
    }
}
