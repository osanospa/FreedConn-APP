import XCTest
import ImageIO
@testable import R1PlusApp

final class RTSPProtocolTests: XCTestCase {
    func testParsesSuccessUnsupportedTransportAndErrorResponses() throws {
        let success = try RTSPResponse.parse(Data("RTSP/1.0 200 OK\r\nCSeq: 2\r\nSession: abc123;timeout=30\r\nContent-Length: 4\r\n\r\ntest".utf8))
        XCTAssertEqual(success.statusCode, 200)
        XCTAssertEqual(success.header("session"), "abc123;timeout=30")
        XCTAssertEqual(success.body, Data("test".utf8))
        XCTAssertNoThrow(try success.validateCSequence(2))
        XCTAssertThrowsError(try success.validateCSequence(3)) { XCTAssertEqual($0 as? RTSPError, .invalidCSequence) }

        let unsupported = try RTSPResponse.parse(Data("RTSP/1.0 461 Unsupported Transport\r\nCSeq: 3\r\n\r\n".utf8))
        XCTAssertThrowsError(try unsupported.requireSuccess()) { XCTAssertEqual($0 as? RTSPError, .udpTransportRejected) }

        let error = try RTSPResponse.parse(Data("RTSP/1.0 500 Camera Busy\r\nCSeq: 4\r\n\r\n".utf8))
        XCTAssertThrowsError(try error.requireSuccess()) { XCTAssertEqual($0 as? RTSPError, .serverStatus(500)) }
    }

    func testSelectsMJPEGTrackUsingResponseBasePrecedence() throws {
        let sdp = "v=0\r\nm=video 0 RTP/AVP 26\r\na=control:trackID=1\r\n"
        let request = try XCTUnwrap(URL(string: "rtsp://camera/request/live"))
        let contentLocation = try XCTUnwrap(URL(string: "rtsp://camera/location/stream.sdp"))
        let contentBase = try XCTUnwrap(URL(string: "rtsp://camera/base/"))

        XCTAssertEqual(try SDPDescription.parse(sdp).mjpegTrack(baseURL: contentBase).controlURL.absoluteString, "rtsp://camera/base/trackID=1")
        XCTAssertEqual(RTSPResponse(statusCode: 200, reasonPhrase: "OK", headers: ["Content-Base": contentBase.absoluteString, "Content-Location": contentLocation.absoluteString]).contentBase(requestURL: request), contentBase)
        XCTAssertEqual(RTSPResponse(statusCode: 200, reasonPhrase: "OK", headers: ["Content-Location": contentLocation.absoluteString]).contentBase(requestURL: request), contentLocation)
        XCTAssertEqual(RTSPResponse(statusCode: 200, reasonPhrase: "OK").contentBase(requestURL: request), request)
    }

    func testResolvesGeneralPlusRelativeControlInsideContentBaseQueryPath() throws {
        let sdp = "v=0\r\nm=video 0 RTP/AVP 26\r\na=control:track1\r\n"
        let contentBase = try XCTUnwrap(URL(string: "rtsp://192.168.25.1:8080/?action=stream/"))

        let track = try SDPDescription.parse(sdp).mjpegTrack(baseURL: contentBase)

        XCTAssertEqual(track.controlURL.absoluteString, "rtsp://192.168.25.1:8080/?action=stream/track1")
    }

    func testSelectsOnlyExactUDPUnicastTransportAlternative() throws {
        let selected = try RTSPTransport.selectUDP(
            from: "RTP/AVP/TCP;unicast;interleaved=0-1, RTP/AVP;unicast;client_port=5000-5001;server_port=6970-6971",
            expectedClientPorts: .init(rtp: 5000, rtcp: 5001)
        )
        XCTAssertEqual(selected.serverPorts, .init(rtp: 6970, rtcp: 6971))

        for value in [
            "RTP/AVP/TCP;unicast;client_port=5000-5001;server_port=6970-6971",
            "RTP/AVP;multicast;client_port=5000-5001;server_port=6970-6971",
            "RTP/AVP;unicast;client_port=5002-5003;server_port=6970-6971",
            "RTP/AVP;unicast;client_port=5000-5001;server_port=0-1",
            "RTP/AVP;unicast;client_port=5000-5001"
        ] {
            XCTAssertThrowsError(try RTSPTransport.selectUDP(from: value, expectedClientPorts: .init(rtp: 5000, rtcp: 5001))) {
                XCTAssertEqual($0 as? RTSPError, .unexpectedTransport)
            }
        }
    }

    func testDepacketizesSinglePacketGeneratedTablesWithoutJPEGMarkers() throws {
        let scan: [UInt8] = [0x2b, 0x00, 0xff, 0x00, 0x7f]
        let packet = try RTPJPEGPacket.parse(Self.packet(sequence: 1, timestamp: 7, ssrc: 9, offset: 0, marker: true, type: 1, quality: 50, widthBlocks: 0, heightBlocks: 0, bytes: scan))
        XCTAssertEqual(packet.width, 2048)
        XCTAssertEqual(packet.height, 2048)
        XCTAssertEqual(packet.jpegType, 1)
        XCTAssertEqual(packet.quality, 50)
        XCTAssertNil(packet.restart)
        XCTAssertNil(packet.quantizationTables)

        var assembler = RTPJPEGFrameAssembler(limits: .init(maximumFrameBytes: 1_000_000, maximumFrameAge: 1))
        let frame = try XCTUnwrap(assembler.ingest(packet, now: 0))
        XCTAssertTrue(frame.jpegData.starts(with: [0xff, 0xd8, 0xff, 0xdb]))
        XCTAssertEqual(frame.jpegData.suffix(2), Data([0xff, 0xd9]))
        XCTAssertTrue(frame.jpegData.containsSubsequence(Data([0xff, 0xc4])))
        XCTAssertTrue(frame.jpegData.containsSubsequence(Data([0xff, 0xda])))
        XCTAssertFalse(frame.jpegData.dropFirst(2).starts(with: scan))
    }

    func testPassesThroughCompleteJPEGFragmentsFromCamera() throws {
        let completeJPEG = Data([0xff, 0xd8, 0xff, 0xc0, 0x00, 0x11, 0x08, 0x00, 0x10, 0x00, 0x10, 0x03, 0xff, 0xd9])
        let packet = try RTPJPEGPacket.parse(Self.packet(sequence: 1, timestamp: 12, ssrc: 3, offset: 0, marker: true, type: 0, quality: 80, widthBlocks: 2, heightBlocks: 2, bytes: Array(completeJPEG)))
        var assembler = RTPJPEGFrameAssembler()
        let frame = try XCTUnwrap(assembler.ingest(packet, now: 0))
        XCTAssertEqual(frame.jpegData, completeJPEG)
    }

    func testDepacketizesFragmentedExplicitTablesRestartAndSequenceWrap() throws {
        let tables = Data((1...128).map { UInt8(($0 % 255) + 1) })
        let first = try RTPJPEGPacket.parse(Self.packet(sequence: .max, timestamp: 10, ssrc: 44, offset: 0, marker: false, type: 65, quality: 128, widthBlocks: 2, heightBlocks: 2, restart: (interval: 8, first: true, last: false, count: 3), tables: tables, bytes: [0x11, 0x22]))
        XCTAssertEqual(first.restart, .init(interval: 8, first: true, last: false, count: 3))
        XCTAssertEqual(first.quantizationTables, .init(precision: 0, data: tables))

        var assembler = RTPJPEGFrameAssembler(limits: .init(maximumFrameBytes: 100_000, maximumFrameAge: 1))
        XCTAssertNil(try assembler.ingest(first, now: 0))
        let second = try RTPJPEGPacket.parse(Self.packet(sequence: 0, timestamp: 10, ssrc: 44, offset: 2, marker: true, type: 65, quality: 128, widthBlocks: 2, heightBlocks: 2, restart: (interval: 8, first: false, last: true, count: 4), bytes: [0x33]))
        let frame = try XCTUnwrap(assembler.ingest(second, now: 0.1))
        XCTAssertEqual(frame.width, 16)
        XCTAssertEqual(frame.height, 16)
        XCTAssertTrue(frame.jpegData.containsSubsequence(Data([0xff, 0xdd, 0x00, 0x04, 0x00, 0x08])))
        XCTAssertEqual(frame.jpegData.suffix(5), Data([0x11, 0x22, 0x33, 0xff, 0xd9]))
    }

    func testExplicitTablesProduceImageIOSourceForProtocolRealisticScan() throws {
        let fixture = try Self.jpegFixture(width: 16, height: 16)
        let packet = try RTPJPEGPacket.parse(Self.packet(sequence: 1, timestamp: 1, ssrc: 1, offset: 0, marker: true, type: 1, quality: 128, widthBlocks: 2, heightBlocks: 2, tables: fixture.tables, bytes: Array(fixture.scan)))
        var assembler = RTPJPEGFrameAssembler()
        let frame = try XCTUnwrap(assembler.ingest(packet, now: 0))
        let source = CGImageSourceCreateWithData(frame.jpegData as CFData, nil)
        XCTAssertNotNil(source)
        XCTAssertNotNil(source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
    }

    func testDropsLossTimestampSSRCMarkerAndMetadataDamageUntilNextOffsetZero() throws {
        var assembler = RTPJPEGFrameAssembler(limits: .init(maximumFrameBytes: 100_000, maximumFrameAge: 1))
        XCTAssertNil(try assembler.ingest(try RTPJPEGPacket.parse(Self.packet(sequence: 10, timestamp: 1, ssrc: 1, offset: 0, marker: false, bytes: [1, 2])), now: 0))
        XCTAssertThrowsError(try assembler.ingest(try RTPJPEGPacket.parse(Self.packet(sequence: 12, timestamp: 1, ssrc: 1, offset: 2, marker: true, bytes: [3])), now: 0.1)) { XCTAssertEqual($0 as? RTPJPEGError, .sequenceGap) }
        XCTAssertThrowsError(try assembler.ingest(try RTPJPEGPacket.parse(Self.packet(sequence: 13, timestamp: 1, ssrc: 1, offset: 3, marker: true, bytes: [4])), now: 0.2)) { XCTAssertEqual($0 as? RTPJPEGError, .awaitingFrameStart) }

        for changed in [
            Self.packet(sequence: 20, timestamp: 2, ssrc: 1, offset: 0, marker: false, bytes: [1]),
            Self.packet(sequence: 21, timestamp: 3, ssrc: 1, offset: 1, marker: true, bytes: [2]),
            Self.packet(sequence: 30, timestamp: 4, ssrc: 1, offset: 0, marker: false, bytes: [1]),
            Self.packet(sequence: 31, timestamp: 4, ssrc: 2, offset: 1, marker: true, bytes: [2]),
            Self.packet(sequence: 40, timestamp: 5, ssrc: 1, offset: 0, marker: false, type: 1, bytes: [1]),
            Self.packet(sequence: 41, timestamp: 5, ssrc: 1, offset: 1, marker: true, type: 0, bytes: [2]),
            Self.packet(sequence: 50, timestamp: 6, ssrc: 1, offset: 0, marker: true, bytes: [1]),
            Self.packet(sequence: 51, timestamp: 6, ssrc: 1, offset: 1, marker: true, bytes: [2])
        ] {
            do { _ = try assembler.ingest(try RTPJPEGPacket.parse(changed), now: 0.3) } catch { }
        }

        let recovered = try RTPJPEGPacket.parse(Self.packet(sequence: 60, timestamp: 7, ssrc: 3, offset: 0, marker: true, bytes: [0x2b]))
        XCTAssertNotNil(try assembler.ingest(recovered, now: 0.4))
    }

    func testRejectsReservedTypesInvalidQualityAndQuantizationHeaders() throws {
        XCTAssertThrowsError(try RTPJPEGPacket.parse(Self.packet(sequence: 1, timestamp: 1, ssrc: 1, offset: 0, marker: true, type: 2, bytes: [1]))) { XCTAssertEqual($0 as? RTPJPEGError, .unsupportedJPEGType) }
        XCTAssertThrowsError(try RTPJPEGPacket.parse(Self.packet(sequence: 1, timestamp: 1, ssrc: 1, offset: 0, marker: true, quality: 0, bytes: [1]))) { XCTAssertEqual($0 as? RTPJPEGError, .invalidQuality) }
        XCTAssertThrowsError(try RTPJPEGPacket.parse(Self.packet(sequence: 1, timestamp: 1, ssrc: 1, offset: 0, marker: true, quality: 100, bytes: [1]))) { XCTAssertEqual($0 as? RTPJPEGError, .invalidQuality) }
        XCTAssertThrowsError(try RTPJPEGPacket.parse(Self.packet(sequence: 1, timestamp: 1, ssrc: 1, offset: 0, marker: true, quality: 128, tables: Data(repeating: 1, count: 63), bytes: [1]))) { XCTAssertEqual($0 as? RTPJPEGError, .invalidQuantizationTables) }
    }

    private static func packet(sequence: UInt16, timestamp: UInt32, ssrc: UInt32, offset: Int, marker: Bool, type: UInt8 = 1, quality: UInt8 = 50, widthBlocks: UInt8 = 2, heightBlocks: UInt8 = 2, restart: (interval: UInt16, first: Bool, last: Bool, count: UInt16)? = nil, tables: Data? = nil, bytes: [UInt8]) -> Data {
        var data = Data([0x80, marker ? 0x9a : 0x1a, UInt8(sequence >> 8), UInt8(sequence & 0xff)])
        data.append(contentsOf: timestamp.bigEndianBytes)
        data.append(contentsOf: ssrc.bigEndianBytes)
        data.append(contentsOf: [0, UInt8((offset >> 16) & 0xff), UInt8((offset >> 8) & 0xff), UInt8(offset & 0xff), type, quality, widthBlocks, heightBlocks])
        if let restart {
            var flags = restart.count & 0x3fff
            if restart.first { flags |= 0x8000 }
            if restart.last { flags |= 0x4000 }
            data.append(contentsOf: [UInt8(restart.interval >> 8), UInt8(restart.interval & 0xff), UInt8(flags >> 8), UInt8(flags & 0xff)])
        }
        if quality >= 128, offset == 0, let tables {
            data.append(contentsOf: [0, 0, UInt8(tables.count >> 8), UInt8(tables.count & 0xff)])
            data.append(tables)
        }
        data.append(contentsOf: bytes)
        return data
    }

    private static func jpegFixture(width: Int, height: Int) throws -> (tables: Data, scan: Data) {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 127, count: width * height * 4)
        let context = try XCTUnwrap(CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let encoded = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(encoded, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.5] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let jpeg = Data(referencing: encoded)
        var tablesByID: [UInt8: Data] = [:]
        var scanRange: Range<Int>?
        var index = 2
        while index + 4 <= jpeg.count {
            guard jpeg[index] == 0xff else { index += 1; continue }
            let marker = jpeg[index + 1]
            let length = Int(jpeg[index + 2]) << 8 | Int(jpeg[index + 3])
            guard length >= 2, index + 2 + length <= jpeg.count else {
                XCTFail("Invalid JPEG segment length")
                break
            }
            if marker == 0xda {
                let scanStart = index + 2 + length
                scanRange = try entropyScanRange(in: jpeg, startingAt: scanStart)
                break
            }
            if marker == 0xdb {
                var cursor = index + 4
                let end = index + 2 + length
                while cursor < end {
                    let tableInfo = jpeg[cursor]
                    let precision = tableInfo >> 4
                    let tableID = tableInfo & 0x0f
                    XCTAssertEqual(precision, 0, "RFC 2435 supports only 8-bit quantization tables")
                    XCTAssertLessThanOrEqual(tableID, 1)
                    XCTAssertNil(tablesByID[tableID])
                    cursor += 1
                    guard cursor + 64 <= end else {
                        XCTFail("Truncated quantization table")
                        break
                    }
                    tablesByID[tableID] = jpeg.subdata(in: cursor..<(cursor + 64))
                    cursor += 64
                }
                XCTAssertEqual(cursor, end)
            }
            index += 2 + length
        }
        let range = try XCTUnwrap(scanRange)
        let luma = try XCTUnwrap(tablesByID[0])
        let chroma = tablesByID[1] ?? luma
        return (luma + chroma, jpeg.subdata(in: range))
    }

    private static func entropyScanRange(in jpeg: Data, startingAt start: Int) throws -> Range<Int> {
        var cursor = start
        while cursor + 1 < jpeg.count {
            guard jpeg[cursor] == 0xff else {
                cursor += 1
                continue
            }
            let following = jpeg[cursor + 1]
            if following == 0x00 || following == 0xff || (0xd0...0xd7).contains(following) {
                cursor += 2
                continue
            }
            guard following == 0xd9 else {
                throw FixtureError.unexpectedScanMarker(following)
            }
            return start..<cursor
        }
        throw FixtureError.missingEOI
    }

    private enum FixtureError: Error {
        case unexpectedScanMarker(UInt8)
        case missingEOI
    }
}

private extension UInt32 {
    var bigEndianBytes: [UInt8] { [UInt8(self >> 24), UInt8((self >> 16) & 0xff), UInt8((self >> 8) & 0xff), UInt8(self & 0xff)] }
}

private extension Data {
    func containsSubsequence(_ other: Data) -> Bool { range(of: other) != nil }
}
