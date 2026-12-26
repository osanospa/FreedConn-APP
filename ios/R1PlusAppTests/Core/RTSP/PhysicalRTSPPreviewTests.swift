import AVFoundation
import XCTest
@testable import R1PlusApp

final class PhysicalRTSPPreviewTests: XCTestCase {
    func testPhysicalR1PlusDeliversDecodedUDPJPEGFrame() async throws {
        #if R1PLUS_LIVE_TEST
        let client = RTSPMJPEGClient(
            control: NetworkRTSPControlTransport(),
            datagrams: NetworkRTPDatagramTransport()
        )
        do {
            try await client.start()
            var assembler = RTPJPEGFrameAssembler()
            let frame = try await client.nextFrame(assembler: &assembler) {
                ProcessInfo.processInfo.systemUptime
            }
            XCTAssertGreaterThan(frame.jpegData.count, 100)
            XCTAssertEqual(frame.jpegData.prefix(2), Data([0xff, 0xd8]))
            XCTAssertEqual(frame.jpegData.suffix(2), Data([0xff, 0xd9]))
            XCTAssertEqual(frame.width, 480)
            XCTAssertEqual(frame.height, 272)
            try await client.stop()
        } catch {
            await client.cancel()
            throw error
        }
        #else
        throw XCTSkip("Set R1PLUS_LIVE_TEST for an explicitly authorized physical camera check.")
        #endif
    }




    func testPhysicalIntercomDownloadSample() async throws {
        #if R1PLUS_LIVE_TEST
        let client = GPSocketClient(transport: NetworkGPSocketTransport(timeout: .seconds(5)))
        let reader = DeviceStorageReader(client: client)
        let listing = await reader.readListing()
        guard case let .available(items, _) = listing, let first = items.first else {
            XCTFail("Remote listing unavailable")
            return
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("r1plus-sample-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var reportedBytes: UInt64 = 0
        let started = ProcessInfo.processInfo.systemUptime
        let outcome = await reader.download(
            index: first.listingIndex,
            fileName: "sample.mov",
            expectedSize: first.sizeBytes,
            timestamp: first.timestamp,
            destinationDirectory: directory,
            onProgress: { bytes in reportedBytes = bytes }
        )
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        let restored = await reader.didRestoreRecordModeAfterLastListing()
        print("R1PLUS_SAMPLE count=\(items.count) index=\(first.listingIndex) name=\(first.name) expected=\(first.sizeBytes) outcome=\(outcome) elapsed=\(elapsed) restored=\(restored)")
        guard case let .success(url) = outcome else {
            XCTFail("Sample download failed: \(outcome)")
            return
        }
        let data = try Data(contentsOf: url)
        print("R1PLUS_SAMPLE bytes=\(data.count) progressBytes=\(reportedBytes) header=\(data.prefix(32).map { String(format: "%02x", $0) }.joined())")
        let asset = AVURLAsset(url: url)
        let playable = try await asset.load(.isPlayable)
        let duration = try await asset.load(.duration)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        var sizeDescription = "none"
        var codec = "none"
        if let track = videoTracks.first {
            let size = try await track.load(.naturalSize)
            let formats = try await track.load(.formatDescriptions)
            sizeDescription = "\(Int(size.width))x\(Int(size.height))"
            if let format = formats.first {
                let subType = CMFormatDescriptionGetMediaSubType(format)
                codec = String(format: "%c%c%c%c", (subType >> 24) & 0xff, (subType >> 16) & 0xff, (subType >> 8) & 0xff, subType & 0xff)
            }
        }
        print("R1PLUS_SAMPLE_AV playable=\(playable) duration=\(duration.seconds) size=\(sizeDescription) codec=\(codec) tracks=\(videoTracks.count)")
        XCTAssertTrue(restored)
        XCTAssertGreaterThan(data.count, 0)
        #else
        throw XCTSkip("Set R1PLUS_LIVE_TEST for an explicitly authorized physical camera check.")
        #endif
    }
}
