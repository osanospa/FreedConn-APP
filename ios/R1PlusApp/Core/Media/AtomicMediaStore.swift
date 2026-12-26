import Foundation
import Darwin

enum StoredMediaOrigin: String, Equatable, Sendable {
    case localSnapshot
    case localRecording
}

struct StoredMedia: Equatable, Sendable {
    let url: URL
    let origin: StoredMediaOrigin
    let claimsDeviceRecording: Bool
}

enum MediaStoreError: Error, Equatable {
    case invalidName
    case sourceUnavailable
    case alreadyExists
    case publicationFailed
}

protocol SnapshotPublishing: Sendable {
    func publishSnapshot(from source: URL, named name: String) throws -> StoredMedia
}

protocol LocalRecordingPublishing: Sendable {
    func publishRecording(from source: URL, named name: String) throws -> StoredMedia
}

struct AtomicMediaStore: SnapshotPublishing, LocalRecordingPublishing, Sendable {
    let rootDirectory: URL

    init(rootDirectory: URL) { self.rootDirectory = rootDirectory }

    func publishSnapshot(from source: URL, named name: String) throws -> StoredMedia {
        try publish(from: source, named: name, origin: .localSnapshot)
    }

    func publishRecording(from source: URL, named name: String) throws -> StoredMedia {
        try publish(from: source, named: name, origin: .localRecording)
    }

    private func publish(from source: URL, named name: String, origin: StoredMediaOrigin) throws -> StoredMedia {
        guard Self.isValidFileName(name) else { throw MediaStoreError.invalidName }
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path, isDirectory: &isDirectory), !isDirectory.boolValue else { throw MediaStoreError.sourceUnavailable }
        do { try fileManager.createDirectory(at: rootDirectory, withIntermediateDirectories: true) }
        catch { throw MediaStoreError.publicationFailed }

        let staging = rootDirectory.appendingPathComponent(".staging-\(UUID().uuidString)")
        let destination = rootDirectory.appendingPathComponent(name)
        do {
            try fileManager.copyItem(at: source, to: staging)
            defer { try? fileManager.removeItem(at: staging) }
            let result = staging.path.withCString { staged in destination.path.withCString { target in Darwin.link(staged, target) } }
            guard result == 0 else {
                if errno == EEXIST { throw MediaStoreError.alreadyExists }
                throw MediaStoreError.publicationFailed
            }
            return StoredMedia(url: destination, origin: origin, claimsDeviceRecording: false)
        } catch let error as MediaStoreError {
            try? fileManager.removeItem(at: staging)
            throw error
        } catch {
            try? fileManager.removeItem(at: staging)
            throw MediaStoreError.publicationFailed
        }
    }

    private static func isValidFileName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains(":") && name.utf8.count <= 255
    }
}

/// Private, bounded, length-prefixed frame storage. It is not standard MJPEG and is not device-side recording.
final class LocalMJPEGRecording: @unchecked Sendable {
    enum RecordingError: Error, Equatable {
        case frameTooLarge, recordingTooLarge, recordingTooLong, stagingExists, alreadyFinished, writeFailed
    }

    private let lock = NSLock()
    private let stagingURL: URL
    private let maximumFrameBytes: Int
    private let maximumRecordingBytes: Int64
    private let maximumDuration: TimeInterval
    private let now: @Sendable () -> TimeInterval
    private let startedAt: TimeInterval
    private var bytesWritten: Int64 = 0
    private var finished = false
    private let handle: FileHandle

    init(stagingURL: URL, maximumFrameBytes: Int = 4 * 1024 * 1024, maximumRecordingBytes: Int64 = 2 * 1024 * 1024 * 1024, maximumDuration: TimeInterval = 60 * 60, now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) throws {
        self.stagingURL = stagingURL
        self.maximumFrameBytes = maximumFrameBytes
        self.maximumRecordingBytes = maximumRecordingBytes
        self.maximumDuration = maximumDuration
        self.now = now
        self.startedAt = now()
        let descriptor = stagingURL.path.withCString { Darwin.open($0, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR) }
        guard descriptor >= 0 else {
            if errno == EEXIST { throw RecordingError.stagingExists }
            throw RecordingError.writeFailed
        }
        handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    func append(_ frame: MJPEGFrame) throws {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { throw RecordingError.alreadyFinished }
        guard now() - startedAt <= maximumDuration else { throw RecordingError.recordingTooLong }
        guard frame.jpegData.count <= maximumFrameBytes, frame.jpegData.count <= Int(UInt32.max) else { throw RecordingError.frameTooLarge }
        let nextSize = bytesWritten + 4 + Int64(frame.jpegData.count)
        guard nextSize <= maximumRecordingBytes else { throw RecordingError.recordingTooLarge }
        var length = UInt32(frame.jpegData.count).bigEndian
        do {
            try withUnsafeBytes(of: &length) { try handle.write(contentsOf: Data($0)) }
            try handle.write(contentsOf: frame.jpegData)
            bytesWritten = nextSize
        } catch { throw RecordingError.writeFailed }
    }

    func finish(publishingTo store: AtomicMediaStore, named name: String) throws -> StoredMedia {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { throw RecordingError.alreadyFinished }
        finished = true
        defer { try? FileManager.default.removeItem(at: stagingURL) }
        do {
            try handle.close()
            return try store.publishRecording(from: stagingURL, named: name)
        } catch let error as MediaStoreError { throw error }
        catch { throw RecordingError.writeFailed }
    }

    func cancel() {
        lock.lock(); defer { lock.unlock() }
        guard !finished else { return }
        finished = true
        try? handle.close()
        try? FileManager.default.removeItem(at: stagingURL)
    }
}

struct LocalMJPEGRecordingReader: Sendable {
    enum ReaderError: Error, Equatable { case unavailable, recordingTooLarge, frameTooLarge, truncated }
    let maximumFrameBytes: Int
    let maximumRecordingBytes: Int64

    init(maximumFrameBytes: Int = 4 * 1024 * 1024, maximumRecordingBytes: Int64 = 2 * 1024 * 1024 * 1024) {
        self.maximumFrameBytes = maximumFrameBytes
        self.maximumRecordingBytes = maximumRecordingBytes
    }

    func readFrames(from url: URL) throws -> [Data] {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { throw ReaderError.unavailable }
        guard size.int64Value <= maximumRecordingBytes else { throw ReaderError.recordingTooLarge }
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) }
        catch { throw ReaderError.unavailable }
        defer { try? handle.close() }
        var frames: [Data] = []
        var consumed: Int64 = 0
        while consumed < size.int64Value {
            let prefix: Data
            do { prefix = try handle.read(upToCount: 4) ?? Data() }
            catch { throw ReaderError.truncated }
            guard prefix.count == 4 else { throw ReaderError.truncated }
            consumed += 4
            let length = prefix.reduce(0) { ($0 << 8) | Int($1) }
            guard length <= maximumFrameBytes else { throw ReaderError.frameTooLarge }
            guard consumed + Int64(length) <= size.int64Value else { throw ReaderError.truncated }
            let frame: Data
            do { frame = try handle.read(upToCount: length) ?? Data() }
            catch { throw ReaderError.truncated }
            guard frame.count == length else { throw ReaderError.truncated }
            consumed += Int64(length)
            frames.append(frame)
        }
        return frames
    }
}
