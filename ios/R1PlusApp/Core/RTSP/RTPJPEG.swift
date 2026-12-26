import Foundation

enum RTPJPEGError: Error, Equatable {
    case invalidPacket
    case unsupportedPayload
    case unsupportedJPEGType
    case invalidQuality
    case invalidQuantizationTables
    case invalidRestartHeader
    case invalidFragment
    case inconsistentMetadata
    case sequenceGap
    case awaitingFrameStart
    case frameTimedOut
    case frameTooLarge
}

struct RTPJPEGRestart: Equatable, Sendable {
    let interval: UInt16
    let first: Bool
    let last: Bool
    let count: UInt16
}

struct RTPJPEGQuantizationTables: Equatable, Sendable {
    let precision: UInt8
    let data: Data
}

struct RTPJPEGPacket: Equatable, Sendable {
    let sequenceNumber: UInt16
    let timestamp: UInt32
    let ssrc: UInt32
    let marker: Bool
    let payloadType: UInt8
    let fragmentOffset: Int
    let jpegType: UInt8
    let quality: UInt8
    let width: Int
    let height: Int
    let restart: RTPJPEGRestart?
    let quantizationTables: RTPJPEGQuantizationTables?
    let fragment: Data

    static func parse(_ data: Data, expectedPayloadType: UInt8 = 26) throws -> RTPJPEGPacket {
        guard data.count >= 20, data[0] >> 6 == 2 else { throw RTPJPEGError.invalidPacket }
        let hasPadding = data[0] & 0x20 != 0
        let hasExtension = data[0] & 0x10 != 0
        let csrcCount = Int(data[0] & 0x0f)
        let payloadType = data[1] & 0x7f
        guard payloadType == expectedPayloadType else { throw RTPJPEGError.unsupportedPayload }
        var index = 12 + csrcCount * 4
        guard index <= data.count else { throw RTPJPEGError.invalidPacket }
        if hasExtension {
            guard index + 4 <= data.count else { throw RTPJPEGError.invalidPacket }
            let words = Int(data[index + 2]) << 8 | Int(data[index + 3])
            index += 4 + words * 4
        }
        guard index + 8 <= data.count else { throw RTPJPEGError.invalidPacket }
        let offset = Int(data[index + 1]) << 16 | Int(data[index + 2]) << 8 | Int(data[index + 3])
        let jpegType = data[index + 4]
        let quality = data[index + 5]
        let width = data[index + 6] == 0 ? 2048 : Int(data[index + 6]) * 8
        let height = data[index + 7] == 0 ? 2048 : Int(data[index + 7]) * 8
        index += 8

        guard jpegType == 0 || jpegType == 1 || jpegType == 64 || jpegType == 65 else { throw RTPJPEGError.unsupportedJPEGType }
        guard (1...99).contains(quality) || quality >= 128 else { throw RTPJPEGError.invalidQuality }

        var restart: RTPJPEGRestart?
        if jpegType >= 64 {
            guard index + 4 <= data.count else { throw RTPJPEGError.invalidRestartHeader }
            let interval = UInt16(data[index]) << 8 | UInt16(data[index + 1])
            let value = UInt16(data[index + 2]) << 8 | UInt16(data[index + 3])
            restart = RTPJPEGRestart(interval: interval, first: value & 0x8000 != 0, last: value & 0x4000 != 0, count: value & 0x3fff)
            guard interval > 0 else { throw RTPJPEGError.invalidRestartHeader }
            index += 4
        }

        var tables: RTPJPEGQuantizationTables?
        if quality >= 128, offset == 0 {
            guard index + 4 <= data.count else { throw RTPJPEGError.invalidQuantizationTables }
            let mbz = data[index]
            let precision = data[index + 1]
            let tableLength = Int(data[index + 2]) << 8 | Int(data[index + 3])
            index += 4
            guard mbz == 0, precision == 0, tableLength == 64 || tableLength == 128, index + tableLength <= data.count else {
                throw RTPJPEGError.invalidQuantizationTables
            }
            let bytes = data.subdata(in: index..<(index + tableLength))
            guard !bytes.contains(0) else { throw RTPJPEGError.invalidQuantizationTables }
            tables = RTPJPEGQuantizationTables(precision: precision, data: bytes)
            index += tableLength
        }

        var end = data.count
        if hasPadding {
            guard let padding = data.last, padding > 0, Int(padding) <= end - index else { throw RTPJPEGError.invalidPacket }
            end -= Int(padding)
        }
        guard index < end else { throw RTPJPEGError.invalidFragment }
        return RTPJPEGPacket(
            sequenceNumber: UInt16(data[2]) << 8 | UInt16(data[3]),
            timestamp: UInt32(data[4]) << 24 | UInt32(data[5]) << 16 | UInt32(data[6]) << 8 | UInt32(data[7]),
            ssrc: UInt32(data[8]) << 24 | UInt32(data[9]) << 16 | UInt32(data[10]) << 8 | UInt32(data[11]),
            marker: data[1] & 0x80 != 0,
            payloadType: payloadType,
            fragmentOffset: offset,
            jpegType: jpegType,
            quality: quality,
            width: width,
            height: height,
            restart: restart,
            quantizationTables: tables,
            fragment: data.subdata(in: index..<end)
        )
    }
}

struct MJPEGFrame: Equatable, Sendable {
    let jpegData: Data
    let width: Int
    let height: Int
    let timestamp: UInt32
}

struct RTPJPEGFrameAssembler: Sendable {
    struct Limits: Equatable, Sendable {
        let maximumFrameBytes: Int
        let maximumFrameAge: TimeInterval
    }

    private struct Pending: Sendable {
        let timestamp: UInt32
        let ssrc: UInt32
        var nextSequence: UInt16
        var scan: Data
        let jpegType: UInt8
        let quality: UInt8
        let width: Int
        let height: Int
        let restartInterval: UInt16?
        let tables: Data
        let startedAt: TimeInterval
    }

    private let limits: Limits
    private var pending: Pending?
    private var awaitingFrameStart = false

    init(limits: Limits = .init(maximumFrameBytes: 4 * 1024 * 1024, maximumFrameAge: 2)) {
        self.limits = limits
    }

    mutating func ingest(_ packet: RTPJPEGPacket, now: TimeInterval) throws -> MJPEGFrame? {
        if packet.fragmentOffset == 0 {
            let tables = try Self.tables(for: packet)
            pending = Pending(timestamp: packet.timestamp, ssrc: packet.ssrc, nextSequence: packet.sequenceNumber &+ 1, scan: packet.fragment, jpegType: packet.jpegType, quality: packet.quality, width: packet.width, height: packet.height, restartInterval: packet.restart?.interval, tables: tables, startedAt: now)
            awaitingFrameStart = false
        } else {
            guard !awaitingFrameStart, var frame = pending else { throw RTPJPEGError.awaitingFrameStart }
            guard frame.timestamp == packet.timestamp, frame.ssrc == packet.ssrc else { return try drop(RTPJPEGError.inconsistentMetadata) }
            guard frame.nextSequence == packet.sequenceNumber, frame.scan.count == packet.fragmentOffset else { return try drop(RTPJPEGError.sequenceGap) }
            guard frame.jpegType == packet.jpegType, frame.quality == packet.quality, frame.width == packet.width, frame.height == packet.height, frame.restartInterval == packet.restart?.interval else {
                return try drop(RTPJPEGError.inconsistentMetadata)
            }
            guard packet.quantizationTables == nil else { return try drop(RTPJPEGError.invalidQuantizationTables) }
            guard now - frame.startedAt <= limits.maximumFrameAge else { return try drop(RTPJPEGError.frameTimedOut) }
            frame.scan.append(packet.fragment)
            frame.nextSequence = packet.sequenceNumber &+ 1
            pending = frame
        }

        guard let frame = pending else { throw RTPJPEGError.invalidFragment }
        let estimatedHeaderBytes = 1024
        guard frame.scan.count <= limits.maximumFrameBytes - min(limits.maximumFrameBytes, estimatedHeaderBytes) else { return try drop(RTPJPEGError.frameTooLarge) }
        guard packet.marker else { return nil }
        pending = nil
        awaitingFrameStart = false
        let completeJPEG = frame.scan.count >= 4
            && frame.scan.prefix(2) == Data([0xff, 0xd8])
            && frame.scan.suffix(2) == Data([0xff, 0xd9])
        let jpeg = completeJPEG ? frame.scan : Self.makeJPEG(from: frame)
        guard jpeg.count <= limits.maximumFrameBytes else { throw RTPJPEGError.frameTooLarge }
        return MJPEGFrame(jpegData: jpeg, width: frame.width, height: frame.height, timestamp: frame.timestamp)
    }

    mutating func reset() {
        pending = nil
        awaitingFrameStart = false
    }

    private mutating func drop<T>(_ error: RTPJPEGError) throws -> T {
        pending = nil
        awaitingFrameStart = true
        throw error
    }

    private static func tables(for packet: RTPJPEGPacket) throws -> Data {
        if let explicit = packet.quantizationTables {
            return explicit.data.count == 64 ? explicit.data + explicit.data : explicit.data
        }
        guard packet.quality < 128 else { throw RTPJPEGError.invalidQuantizationTables }
        return generatedTables(quality: Int(packet.quality))
    }

    private static func generatedTables(quality: Int) -> Data {
        let scale = quality < 50 ? 5000 / quality : 200 - quality * 2
        return Data((lumaQuantizer + chromaQuantizer).map { value in
            UInt8(max(1, min(255, (value * scale + 50) / 100)))
        })
    }

    private static func makeJPEG(from frame: Pending) -> Data {
        var output = Data([0xff, 0xd8])
        appendSegment(marker: 0xdb, payload: Data([0]) + frame.tables.prefix(64), to: &output)
        appendSegment(marker: 0xdb, payload: Data([1]) + frame.tables.suffix(64), to: &output)
        appendHuffmanTables(to: &output)

        var sof = Data([8, UInt8(frame.height >> 8), UInt8(frame.height & 0xff), UInt8(frame.width >> 8), UInt8(frame.width & 0xff), 3])
        sof.append(contentsOf: [1, frame.jpegType & 0x3f == 0 ? 0x21 : 0x22, 0, 2, 0x11, 1, 3, 0x11, 1])
        appendSegment(marker: 0xc0, payload: sof, to: &output)
        if let interval = frame.restartInterval {
            appendSegment(marker: 0xdd, payload: Data([UInt8(interval >> 8), UInt8(interval & 0xff)]), to: &output)
        }
        appendSegment(marker: 0xda, payload: Data([3, 1, 0, 2, 0x11, 3, 0x11, 0, 63, 0]), to: &output)
        output.append(frame.scan)
        output.append(contentsOf: [0xff, 0xd9])
        return output
    }

    private static func appendSegment(marker: UInt8, payload: Data, to output: inout Data) {
        let length = payload.count + 2
        output.append(contentsOf: [0xff, marker, UInt8(length >> 8), UInt8(length & 0xff)])
        output.append(payload)
    }

    private static func appendHuffmanTables(to output: inout Data) {
        appendHuffmanTable(classAndID: 0x00, bits: dcLumaBits, values: Array(0...11), to: &output)
        appendHuffmanTable(classAndID: 0x10, bits: acLumaBits, values: acLumaValues, to: &output)
        appendHuffmanTable(classAndID: 0x01, bits: dcChromaBits, values: Array(0...11), to: &output)
        appendHuffmanTable(classAndID: 0x11, bits: acChromaBits, values: acChromaValues, to: &output)
    }

    private static func appendHuffmanTable(classAndID: UInt8, bits: [UInt8], values: [UInt8], to output: inout Data) {
        appendSegment(marker: 0xc4, payload: Data([classAndID] + bits + values), to: &output)
    }

    private static let lumaQuantizer = [16,11,10,16,24,40,51,61,12,12,14,19,26,58,60,55,14,13,16,24,40,57,69,56,14,17,22,29,51,87,80,62,18,22,37,56,68,109,103,77,24,35,55,64,81,104,113,92,49,64,78,87,103,121,120,101,72,92,95,98,112,100,103,99]
    private static let chromaQuantizer = [17,18,24,47,99,99,99,99,18,21,26,66,99,99,99,99,24,26,56,99,99,99,99,99,47,66,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99,99]
    private static let dcLumaBits: [UInt8] = [0,1,5,1,1,1,1,1,1,0,0,0,0,0,0,0]
    private static let dcChromaBits: [UInt8] = [0,3,1,1,1,1,1,1,1,1,1,0,0,0,0,0]
    private static let acLumaBits: [UInt8] = [0,2,1,3,3,2,4,3,5,5,4,4,0,0,1,125]
    private static let acChromaBits: [UInt8] = [0,2,1,2,4,4,3,4,7,5,4,4,0,1,2,119]
    private static let acLumaValues: [UInt8] = [1,2,3,0,4,17,5,18,33,49,65,6,19,81,97,7,34,113,20,50,129,145,161,8,35,66,177,193,21,82,209,240,36,51,98,114,130,9,10,22,23,24,25,26,37,38,39,40,41,42,52,53,54,55,56,57,58,67,68,69,70,71,72,73,74,83,84,85,86,87,88,89,90,99,100,101,102,103,104,105,106,115,116,117,118,119,120,121,122,131,132,133,134,135,136,137,138,146,147,148,149,150,151,152,153,154,162,163,164,165,166,167,168,169,170,178,179,180,181,182,183,184,185,186,194,195,196,197,198,199,200,201,202,210,211,212,213,214,215,216,217,218,225,226,227,228,229,230,231,232,233,234,241,242,243,244,245,246,247,248,249,250]
    private static let acChromaValues: [UInt8] = [0,1,2,3,17,4,5,33,49,6,18,65,81,7,97,113,19,34,50,129,8,20,66,145,161,177,193,9,35,51,82,240,21,98,114,209,10,22,36,52,225,37,241,23,24,25,26,38,39,40,41,42,53,54,55,56,57,58,67,68,69,70,71,72,73,74,83,84,85,86,87,88,89,90,99,100,101,102,103,104,105,106,115,116,117,118,119,120,121,122,130,131,132,133,134,135,136,137,138,146,147,148,149,150,151,152,153,154,162,163,164,165,166,167,168,169,170,178,179,180,181,182,183,184,185,186,194,195,196,197,198,199,200,201,202,210,211,212,213,214,215,216,217,218,226,227,228,229,230,231,232,233,234,242,243,244,245,246,247,248,249,250]
}
