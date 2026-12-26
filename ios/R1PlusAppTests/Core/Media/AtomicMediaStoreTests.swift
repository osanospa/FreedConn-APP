import XCTest
@testable import R1PlusApp

final class AtomicMediaStoreTests: XCTestCase {
    func testPublishesSnapshotCreateOnlyAndPreservesSource() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.jpg")
        let library = root.appendingPathComponent("library", isDirectory: true)
        let original = Data([0xff, 0xd8, 1, 0xff, 0xd9])
        try original.write(to: source)
        let store = AtomicMediaStore(rootDirectory: library)

        let result = try store.publishSnapshot(from: source, named: "ride.jpg")
        XCTAssertEqual(try Data(contentsOf: result.url), original)
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(result.origin, .localSnapshot)
        XCTAssertFalse(result.claimsDeviceRecording)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.path).sorted(), ["ride.jpg"])
    }

    func testCollisionAndRaceNeverReplaceExistingMedia() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceA = root.appendingPathComponent("a.jpg")
        let sourceB = root.appendingPathComponent("b.jpg")
        try Data("first".utf8).write(to: sourceA)
        try Data("second".utf8).write(to: sourceB)
        let library = root.appendingPathComponent("library", isDirectory: true)
        let store = AtomicMediaStore(rootDirectory: library)
        let outcomes = await withTaskGroup(of: Result<StoredMedia, Error>.self) { group in
            group.addTask { Result { try store.publishSnapshot(from: sourceA, named: "same.jpg") } }
            group.addTask { Result { try store.publishSnapshot(from: sourceB, named: "same.jpg") } }
            return await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(outcomes.filter { if case .success = $0 { true } else { false } }.count, 1)
        XCTAssertEqual(outcomes.filter { if case .failure(let error) = $0 { return error as? MediaStoreError == .alreadyExists }; return false }.count, 1)
    }

    func testRecordingStagingIsCreateOnlyDurationBoundedReadableAndCleanedAfterFinish() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("staging.r1mjpeg")
        let library = root.appendingPathComponent("library")
        let store = AtomicMediaStore(rootDirectory: library)
        let first = MJPEGFrame(jpegData: Data([0xff, 0xd8, 1, 0xff, 0xd9]), width: 8, height: 8, timestamp: 1)
        let second = MJPEGFrame(jpegData: Data([0xff, 0xd8, 2, 0xff, 0xd9]), width: 8, height: 8, timestamp: 2)
        var now: TimeInterval = 10
        let recording = try LocalMJPEGRecording(stagingURL: staging, maximumFrameBytes: 32, maximumRecordingBytes: 100, maximumDuration: 1, now: { now })
        XCTAssertThrowsError(try LocalMJPEGRecording(stagingURL: staging, now: { now })) { XCTAssertEqual($0 as? LocalMJPEGRecording.RecordingError, .stagingExists) }
        try recording.append(first)
        now = 11.01
        XCTAssertThrowsError(try recording.append(second)) { XCTAssertEqual($0 as? LocalMJPEGRecording.RecordingError, .recordingTooLong) }
        let media = try recording.finish(publishingTo: store, named: "clip.r1mjpeg")
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
        XCTAssertEqual(try LocalMJPEGRecordingReader().readFrames(from: media.url), [first.jpegData])
        XCTAssertFalse(media.url.pathExtension.lowercased() == "mjpeg")
    }

    func testFailedRecordingFinishCleansStaging() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("staging.r1mjpeg")
        let library = root.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: library.appendingPathComponent("clip.r1mjpeg"))
        let recording = try LocalMJPEGRecording(stagingURL: staging, now: { 0 })
        try recording.append(.init(jpegData: Data([0xff, 0xd8, 0xff, 0xd9]), width: 8, height: 8, timestamp: 1))
        XCTAssertThrowsError(try recording.finish(publishingTo: AtomicMediaStore(rootDirectory: library), named: "clip.r1mjpeg")) { XCTAssertEqual($0 as? MediaStoreError, .alreadyExists) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: staging.path))
    }

    func testReaderRejectsTruncatedAndOversizedPrivateRecording() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("bad.r1mjpeg")
        try Data([0, 0, 0, 5, 1, 2]).write(to: file)
        XCTAssertThrowsError(try LocalMJPEGRecordingReader(maximumFrameBytes: 4, maximumRecordingBytes: 20).readFrames(from: file)) { XCTAssertEqual($0 as? LocalMJPEGRecordingReader.ReaderError, .frameTooLarge) }
        XCTAssertThrowsError(try LocalMJPEGRecordingReader(maximumFrameBytes: 8, maximumRecordingBytes: 20).readFrames(from: file)) { XCTAssertEqual($0 as? LocalMJPEGRecordingReader.ReaderError, .truncated) }
    }

    func testRejectsUnsafeNames() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try Data().write(to: source)
        let store = AtomicMediaStore(rootDirectory: root.appendingPathComponent("library"))
        XCTAssertThrowsError(try store.publishSnapshot(from: source, named: "../escape.jpg")) { XCTAssertEqual($0 as? MediaStoreError, .invalidName) }
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
