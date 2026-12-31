import Foundation
import Darwin

enum DeviceStorageVerification: Equatable, Sendable {
    case unavailable
    case accessible(fileCount: UInt16, usedBytes: UInt64)
}

enum DeviceMediaListing: Equatable, Sendable {
    case unavailable
    case available(items: [RemoteIntercomMediaItem], usedBytes: UInt64)
}

enum IntercomDownloadOutcome: Equatable, Sendable {
    case success(URL)
    case cancelled
    case unavailable
}

struct IntercomDeleteOutcome: Equatable, Sendable {
    let acknowledged: Set<UInt16>
    let restored: Bool
}

private final class IntercomDownloadSink: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private let url: URL
    private let maxBytes: UInt64
    private let onProgress: @Sendable (UInt64) -> Void
    private var lastReported: UInt64 = 0
    private(set) var writtenBytes: UInt64 = 0
    private var closed = false

    init(url: URL, maxBytes: UInt64, onProgress: @escaping @Sendable (UInt64) -> Void) throws {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        self.handle = try FileHandle(forWritingTo: url)
        self.url = url
        self.maxBytes = maxBytes
        self.onProgress = onProgress
    }

    func append(_ data: Data) throws {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { throw CocoaError(.fileWriteUnknown) }
        guard data.count <= Int(maxBytes - writtenBytes) else { throw CocoaError(.fileWriteOutOfSpace) }
        try handle.write(contentsOf: data)
        writtenBytes += UInt64(data.count)
        if writtenBytes - lastReported >= 131_072 {
            lastReported = writtenBytes
            onProgress(writtenBytes)
        }
    }

    func close() throws {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        try handle.close()
        onProgress(writtenBytes)
    }

    func discard() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }
}

actor DeviceStorageReader {
    private enum ListingError: Error { case invalidResponse }

    private let client: any DeviceClient
    private let restoreRetryDelays: [Duration]
    private let maximumEntries = 500
    private let maximumPages = 500
    private let entryStride = 13
    private var lastPlaybackListing: DeviceMediaListing?
    private var recordModeRestoredAfterLastListing = true
    private var lastListingDiagnostic = ""
    private var lastPlaybackError = ""
    private var heldPlaybackConnection: PersistentGPSocketConnection?
    private var operationBusy = false
    private var operationWaiters: [CheckedContinuation<Void, Never>] = []

    init(
        client: any DeviceClient,
        restoreRetryDelays: [Duration] = [.milliseconds(300), .milliseconds(700), .seconds(1), .seconds(1.5), .seconds(2), .seconds(2.5), .seconds(3)]
    ) {
        self.client = client
        self.restoreRetryDelays = restoreRetryDelays
    }

    private func acquireOperation() async {
        if !operationBusy {
            operationBusy = true
            return
        }
        await withCheckedContinuation { continuation in
            operationWaiters.append(continuation)
        }
    }

    private func releaseOperation() {
        if operationWaiters.isEmpty {
            operationBusy = false
        } else {
            let next = operationWaiters.removeFirst()
            next.resume()
        }
    }

    func read() async -> DeviceStorageVerification {
        if operationBusy {
            return lastPlaybackListing.map(verification(from:)) ?? .unavailable
        }
        if let lastPlaybackListing {
            return verification(from: lastPlaybackListing)
        }
        do {
            return verification(from: try await readCurrentModeListing())
        } catch {
            return .unavailable
        }
    }

    func readListing() async -> DeviceMediaListing {
        await acquireOperation()
        defer { releaseOperation() }
        recordModeRestoredAfterLastListing = false
        lastListingDiagnostic = ""
        let listing: DeviceMediaListing
        do {
            _ = try await client.request(group: 0, command: 0, payload: Data([2]))
            listing = try await readCurrentModeListing()
        } catch {
            lastListingDiagnostic = "listingError=\(error)"
            listing = .unavailable
        }

        let restored = await restoreRecordMode()
        recordModeRestoredAfterLastListing = restored
        lastListingDiagnostic += " restored=\(restored) listing=\(listing)"
        guard case let .available(items, used) = listing else { return .unavailable }
        lastPlaybackListing = listing
        return .available(items: items, usedBytes: used)
    }

    func listingDiagnostic() -> String { lastListingDiagnostic }
    func preparePlaybackStream() async -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        heldPlaybackConnection?.close()
        heldPlaybackConnection = nil
        lastPlaybackError = ""
        do {
            _ = try await client.request(group: 0, command: 0, payload: Data([2]))
            _ = try await client.request(group: 0, command: 4, payload: Data())
            return true
        } catch {
            lastPlaybackError = "preparePlayback error=\(error)"
            return false
        }
    }

    func sendStartPlaybackHeld(fileNum: UInt16) async -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        heldPlaybackConnection?.close()
        heldPlaybackConnection = nil
        do {
            var payload = Data()
            payload.appendUInt16LE(fileNum)
            let request = try GPSocketCodec.encodeRequest(group: 3, command: 0, payload: payload)
            let connection = PersistentGPSocketConnection()
            _ = try await connection.exchange(request, expected: GPSocketCommand(group: 3, command: 0))
            heldPlaybackConnection = connection
            return true
        } catch {
            lastPlaybackError = "sendStartPlaybackHeld error=\(error)"
            heldPlaybackConnection?.close()
            heldPlaybackConnection = nil
            return false
        }
    }

    func sendStartPlayback(fileNum: UInt16) async -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        do {
            var payload = Data()
            payload.appendUInt16LE(fileNum)
            _ = try await client.request(group: 3, command: 0, payload: payload)
            return true
        } catch {
            lastPlaybackError = "startPlayback error=\(error)"
            return false
        }
    }

    func beginPlayback(fileNum: UInt16) async -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        recordModeRestoredAfterLastListing = false
        lastPlaybackError = ""
        heldPlaybackConnection?.close()
        heldPlaybackConnection = nil
        do {
            _ = try await client.request(group: 0, command: 0, payload: Data([2]))
            _ = try await client.request(group: 0, command: 4, payload: Data())
            var payload = Data()
            payload.appendUInt16LE(fileNum)
            _ = try await client.request(group: 3, command: 0, payload: payload)
            return true
        } catch {
            lastPlaybackError = "beginPlayback error=\(error)"
            heldPlaybackConnection?.close()
            heldPlaybackConnection = nil
            _ = await restoreRecordMode()
            recordModeRestoredAfterLastListing = true
            return false
        }
    }

    func playbackDiagnostic() -> String { lastPlaybackError }

    func legacyRestartStreaming() async -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        do {
            _ = try await client.request(group: 2, command: 0, payload: Data())
            return true
        } catch {
            lastPlaybackError = "legacyRestart error=\(error)"
            return false
        }
    }

    func togglePlaybackPause(fileExtension: UInt8) async {
        await acquireOperation()
        defer { releaseOperation() }
        _ = try? await client.request(group: 3, command: 1, payload: Data([fileExtension]))
    }

    func endPlayback(fileExtension: UInt8) async {
        await acquireOperation()
        defer { releaseOperation() }
        _ = try? await client.request(group: 3, command: 6, payload: Data([fileExtension]))
        heldPlaybackConnection?.close()
        heldPlaybackConnection = nil
        let restored = await restoreRecordMode()
        recordModeRestoredAfterLastListing = restored
        if restored {
            for attempt in 0..<2 {
                do {
                    _ = try await client.request(group: 0, command: 4, payload: Data())
                    break
                } catch {
                    if attempt == 0 { try? await Task.sleep(for: .milliseconds(200)) }
                }
            }
        }
    }

    func formatCard() async -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        recordModeRestoredAfterLastListing = false
        do {
            _ = try? await client.request(group: 0, command: 0, payload: Data([3]))
            try? await Task.sleep(for: .milliseconds(250))
            var payload = Data()
            payload.appendUInt32LE(SettingPolicy.formatID)
            payload.append(UInt8(1))
            payload.append(UInt8(0))
            _ = try await client.request(group: 4, command: 1, payload: payload)
        } catch {
            let restored = await restoreRecordMode(retryingForDownload: true)
            recordModeRestoredAfterLastListing = restored
            return false
        }
        // Wait until the camera is responsive again with a non-empty status payload.
        try? await Task.sleep(for: .seconds(2))
        var responsive = false
        for _ in 0..<60 {
            if Task.isCancelled { break }
            do {
                let status = try await client.request(group: 0, command: 3, payload: Data())
                if !status.trimmingTrailingNUL.isEmpty {
                    responsive = true
                    break
                }
            } catch { }
            try? await Task.sleep(for: .seconds(2))
        }
        guard responsive else {
            let restored = await restoreRecordMode(retryingForDownload: true)
            recordModeRestoredAfterLastListing = restored
            return false
        }
        var restored = await restoreRecordMode(retryingForDownload: true)
        if restored {
            for _ in 0..<2 {
                do { _ = try await client.request(group: 0, command: 4, payload: Data()); break }
                catch { try? await Task.sleep(for: .milliseconds(300)) }
            }
        }
        try? await Task.sleep(for: .seconds(1))
        var empty = false
        for _ in 0..<10 {
            if Task.isCancelled { break }
            do {
                _ = try await client.request(group: 0, command: 0, payload: Data([2]))
                let listing = try await readCurrentModeListing()
                if case let .available(items, _) = listing, items.isEmpty {
                    lastPlaybackListing = listing
                    empty = true
                    break
                }
            } catch { }
            restored = await restoreRecordMode(retryingForDownload: true)
            try? await Task.sleep(for: .seconds(1))
        }
        restored = await restoreRecordMode(retryingForDownload: true)
        if restored {
            for _ in 0..<2 {
                do { _ = try await client.request(group: 0, command: 4, payload: Data()); break }
                catch { try? await Task.sleep(for: .milliseconds(300)) }
            }
        }
        recordModeRestoredAfterLastListing = restored
        return empty && restored
    }

    func deleteFiles(fileNums: [UInt16]) async -> IntercomDeleteOutcome {
        await acquireOperation()
        defer { releaseOperation() }
        recordModeRestoredAfterLastListing = false
        if let gpsocket = client as? GPSocketClient {
            let outcome = await gpsocket.persistentDelete(fileNumbers: fileNums)
            recordModeRestoredAfterLastListing = outcome.restored
            return outcome
        }
        var acknowledged: Set<UInt16> = []
        if !fileNums.isEmpty {
            do {
                _ = try await client.request(group: 0, command: 0, payload: Data([2]))
                for fileNum in fileNums {
                    if Task.isCancelled { break }
                    var payload = Data()
                    payload.appendUInt16LE(fileNum)
                    var deleted = false
                    for command: UInt8 in [8] {
                        do {
                            _ = try await client.request(group: 3, command: command, payload: payload)
                            deleted = true
                            break
                        } catch {
                            continue
                        }
                    }
                    if deleted {
                        acknowledged.insert(fileNum)
                        try? await Task.sleep(for: .milliseconds(120))
                    }
                }
            } catch {
                // Still restore record mode below.
            }
        }
        let restored = await restoreRecordMode(retryingForDownload: true)
        recordModeRestoredAfterLastListing = restored
        if !restored { _ = await restoreRecordMode() }
        return IntercomDeleteOutcome(acknowledged: acknowledged, restored: restored)
    }

    func deleteFile(fileNum: UInt16) async -> Bool {
        let outcome = await deleteFiles(fileNums: [fileNum])
        return outcome.acknowledged.contains(fileNum) && outcome.restored
    }

    /// Official SDK vendor time command. The GPCam SDK documents the vendor
    /// payload as: 0x11, length=17, then "GPVENDOR", reserved 0,0, u16LE year,
    /// month, day, hour, minute, second. Some firmware also accepted the older
    /// 17-byte form; we send the documented 19-byte form and fall back if needed.
    func syncClock(date: Date = Date()) async -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        var core = Data("GPVENDOR".utf8)
        core.append(contentsOf: [0, 0])
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = UInt16(parts.year ?? 2026)
        core.appendUInt16LE(year)
        core.append(UInt8(clamping: parts.month ?? 1))
        core.append(UInt8(clamping: parts.day ?? 1))
        core.append(UInt8(clamping: parts.hour ?? 0))
        core.append(UInt8(clamping: parts.minute ?? 0))
        core.append(UInt8(clamping: parts.second ?? 0))
        var documented = Data([0x11, UInt8(core.count)])
        documented.append(core)
        func send(_ payload: Data) async -> Bool {
            if client is GPSocketClient {
                do {
                    let session = try RawPersistentGPSocket()
                    defer { session.close() }
                    _ = try session.exchange(group: 0xFF, command: 0x00, payload: payload)
                    try? await Task.sleep(for: .milliseconds(350))
                    return true
                } catch { return false }
            }
            do {
                _ = try await client.request(group: 0xFF, command: 0x00, payload: payload)
                return true
            } catch { return false }
        }
        if await send(documented) { return true }
        return await send(core)
    }

    func forceRecordModeAndRestartStreaming() async -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        do {
            _ = try await client.request(group: 0, command: 0, payload: Data([0]))
            _ = try? await client.request(group: 0, command: 4, payload: Data())
            return true
        } catch {
            return false
        }
    }

    func recoverStuckPlaybackModeIfNeeded() async -> Bool {
        await acquireOperation()
        defer { releaseOperation() }
        do {
            let status = try await client.request(group: 0, command: 3, payload: Data())
            guard let mode = status.first, mode == 2 || mode == 3 else { return false }
            _ = try? await client.request(group: 0, command: 0, payload: Data([0]))
            _ = try? await client.request(group: 0, command: 4, payload: Data())
            return true
        } catch {
            return false
        }
    }

    func readThumbnails(
        indices: [Int],
        indexOffset: Int = 1,
        maximumBytesPerThumbnail: Int = 512 * 1_024,
        onThumbnail: (@Sendable (Int, Data) -> Void)? = nil
    ) async -> [Int: Data] {
        await acquireOperation()
        defer { releaseOperation() }
        if Task.isCancelled {
            recordModeRestoredAfterLastListing = true
            return [:]
        }
        recordModeRestoredAfterLastListing = false
        guard !indices.isEmpty else {
            recordModeRestoredAfterLastListing = true
            return [:]
        }
        var enteredPlayback = false
        var results: [Int: Data] = [:]
        do {
            _ = try await client.request(group: 0, command: 0, payload: Data([2]))
            enteredPlayback = true
        } catch {
            enteredPlayback = false
        }
        if enteredPlayback {
            for index in indices.prefix(200) where index >= 0 && index <= Int(UInt16.max) {
                if Task.isCancelled { break }
                var payload = Data()
                payload.appendUInt16LE(UInt16(index + indexOffset))
                var thumbnail = Data()
                do {
                    try await client.download(group: 3, command: 4, payload: payload) { chunk in
                        guard thumbnail.count + chunk.count <= maximumBytesPerThumbnail else {
                            throw GPSocketError.replyTooLarge
                        }
                        thumbnail.append(chunk)
                    }
                    if !thumbnail.isEmpty {
                        results[index] = thumbnail
                        onThumbnail?(index, thumbnail)
                    }
                } catch {
                    continue
                }
            }
        }
        let restored = await restoreRecordMode()
        recordModeRestoredAfterLastListing = restored
        return results
    }


    func download(
        index: Int,
        fileName: String,
        expectedSize: UInt64,
        timestamp: Date,
        destinationDirectory: URL,
        onProgress: @escaping @Sendable (UInt64) -> Void
    ) async -> IntercomDownloadOutcome {
        await acquireOperation()
        defer { releaseOperation() }
        if Task.isCancelled {
            recordModeRestoredAfterLastListing = true
            return .cancelled
        }
        recordModeRestoredAfterLastListing = false
        let (tolerance, overflow) = expectedSize.addingReportingOverflow(4 * 1_024 * 1_024)
        guard let safeName = sanitizeFileName(fileName),
              index >= 0, index < Int(UInt16.max),
              !overflow else {
            recordModeRestoredAfterLastListing = true
            return .unavailable
        }
        do {
            try FileManager.default.createDirectory(at: destinationDirectory, withIntermediateDirectories: true)
        } catch {
            recordModeRestoredAfterLastListing = true
            return .unavailable
        }
        let minimumCap: UInt64 = 64 * 1_024 * 1_024
        let maxBytes = expectedSize > 0
            ? min(UInt64(2 * 1_024 * 1_024 * 1_024), max(tolerance, minimumCap))
            : UInt64(2 * 1_024 * 1_024 * 1_024)
        let stagingURL = destinationDirectory.appendingPathComponent(".download-\(UUID().uuidString).partial")
        let sink: IntercomDownloadSink
        do {
            sink = try IntercomDownloadSink(url: stagingURL, maxBytes: maxBytes, onProgress: onProgress)
        } catch {
            recordModeRestoredAfterLastListing = true
            return .unavailable
        }

        var streamError: Error?
        do {
            _ = try await client.request(group: 0, command: 0, payload: Data([2]))
            var payload = Data()
            payload.appendUInt16LE(UInt16(index + 1))
            try await client.download(group: 3, command: 5, payload: payload) { chunk in
                try sink.append(chunk)
            }
        } catch {
            streamError = error
        }

        let restored = await restoreRecordMode(retryingForDownload: true)
        recordModeRestoredAfterLastListing = restored
        guard restored else {
            sink.discard()
            return .unavailable
        }
        if let streamError {
            sink.discard()
            if streamError is CancellationError || (streamError as? NetworkTransportError) == .cancelled || Task.isCancelled {
                return .cancelled
            }
            return .unavailable
        }
        do {
            try sink.close()
        } catch {
            sink.discard()
            return .unavailable
        }
        guard sink.writtenBytes > 0 else {
            try? FileManager.default.removeItem(at: stagingURL)
            return .unavailable
        }

        let finalURL = destinationDirectory.appendingPathComponent(safeName)
        let linked = stagingURL.path.withCString { staged in
            finalURL.path.withCString { target in Darwin.link(staged, target) }
        }
        defer { try? FileManager.default.removeItem(at: stagingURL) }
        if linked != 0 {
            if errno == EEXIST { return .success(finalURL) }
            return .unavailable
        }
        try? FileManager.default.setAttributes(
            [.creationDate: timestamp, .modificationDate: timestamp],
            ofItemAtPath: finalURL.path
        )
        onProgress(sink.writtenBytes)
        return .success(finalURL)
    }

    private func sanitizeFileName(_ name: String) -> String? {
        guard !name.isEmpty, name.utf8.count <= 200 else { return nil }
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let sanitized = String(name.map { allowed.contains($0) ? $0 : "_" })
        guard sanitized != ".", sanitized != ".." else { return nil }
        return sanitized
    }

    func didRestoreRecordModeAfterLastListing() -> Bool {
        recordModeRestoredAfterLastListing
    }

    private func restoreRecordMode(retryingForDownload: Bool = false) async -> Bool {
        let client = self.client
        let delays: [Duration] = retryingForDownload
            ? restoreRetryDelays
            : [.milliseconds(250), .milliseconds(250)]
        return await Task.detached {
            for attempt in 0...delays.count {
                do {
                    _ = try await client.request(group: 0, command: 0, payload: Data([0]))
                    return true
                } catch {
                    guard attempt < delays.count else { return false }
                    try? await Task.sleep(for: delays[attempt])
                }
            }
            return false
        }.value
    }

    private func verification(from listing: DeviceMediaListing) -> DeviceStorageVerification {
        switch listing {
        case .unavailable:
            return .unavailable
        case let .available(items, usedBytes):
            return .accessible(fileCount: UInt16(items.count), usedBytes: usedBytes)
        }
    }

    private func readCurrentModeListing() async throws -> DeviceMediaListing {
        let countPayload: Data
        do {
            countPayload = try await client.request(group: 3, command: 2, payload: Data())
        } catch {
            // Empty or freshly formatted cards can time out on GetFileCount while
            // GetFileList still answers with the empty-page marker (0x00).
            if error is NetworkTransportError,
               let firstPage = try? await client.request(group: 3, command: 3, payload: Data([0, 0, 0])),
               firstPage.count == 1, firstPage.first == 0 {
                lastPlaybackListing = .available(items: [], usedBytes: 0)
                return .available(items: [], usedBytes: 0)
            }
            throw error
        }
        let fileCount: UInt16
        switch countPayload.count {
        case 1: fileCount = UInt16(countPayload[0])
        case 2: fileCount = try countPayload.readUInt16LE(at: 0)
        default:
            lastListingDiagnostic = "badCountLen=\(countPayload.count)"
            throw ListingError.invalidResponse
        }
        lastListingDiagnostic = "fileCount=\(fileCount)"
        guard fileCount <= maximumEntries else {
            lastListingDiagnostic += " exceedsMax"
            throw ListingError.invalidResponse
        }
        guard fileCount > 0 else { return .available(items: [], usedBytes: 0) }

        var items: [RemoteIntercomMediaItem] = []
        var usedKilobytes: UInt64 = 0
        var start = UInt16(0)
        for _ in 0..<maximumPages {
            try Task.checkCancellation()
            var requestPayload = Data([0])
            requestPayload.append(UInt8(truncatingIfNeeded: start))
            requestPayload.append(UInt8(truncatingIfNeeded: start >> 8))
            let payload = try await client.request(group: 3, command: 3, payload: requestPayload)
            if payload.count == 1, payload.first == 0 { break }
            guard let pageEntryCount = payload.first,
                  pageEntryCount > 0,
                  payload.count == 1 + Int(pageEntryCount) * entryStride,
                  items.count + Int(pageEntryCount) <= maximumEntries else {
                lastListingDiagnostic += " badPageStart=\(items.count) len=\(payload.count) first=\(payload.first ?? 0)"
                throw ListingError.invalidResponse
            }

            let pageStart = Int(start)
            for entryIndex in 0..<Int(pageEntryCount) {
                let offset = 1 + entryIndex * entryStride
                if let item = try? parseEntry(payload, at: offset, listingIndex: pageStart + entryIndex) {
                    let sizeKB = item.sizeBytes / 1_024
                    let (sum, overflow) = usedKilobytes.addingReportingOverflow(sizeKB)
                    guard !overflow else { throw ListingError.invalidResponse }
                    usedKilobytes = sum
                    items.append(item)
                } else {
                    lastListingDiagnostic += " skippedEntryAt=\(pageStart + entryIndex)"
                }
            }
            let advanced = start &+ UInt16(pageEntryCount)
            guard advanced > start else { break }
            start = advanced
            if Int(start) >= Int(fileCount) { break }
        }
        let (usedBytes, overflow) = usedKilobytes.multipliedReportingOverflow(by: 1_024)
        guard !overflow else { throw ListingError.invalidResponse }
        return .available(items: items, usedBytes: usedBytes)
    }

    private func parseEntry(_ payload: Data, at offset: Int, listingIndex: Int) throws -> RemoteIntercomMediaItem? {
        let rawKind = payload[offset]
        let fileNum = try payload.readUInt16LE(at: offset + 1)
        let year = Int(payload[offset + 3]) + 2000
        let month = Int(payload[offset + 4])
        let day = Int(payload[offset + 5])
        let hour = Int(payload[offset + 6])
        let minute = Int(payload[offset + 7])
        let second = Int(payload[offset + 8])
        guard (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour),
              (0...59).contains(minute), (0...59).contains(second) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let timestamp = calendar.date(from: DateComponents(
            timeZone: calendar.timeZone, year: year, month: month, day: day,
            hour: hour, minute: minute, second: second
        )) else { return nil }
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: timestamp)
        guard components.year == year, components.month == month, components.day == day,
              components.hour == hour, components.minute == minute, components.second == second else { return nil }
        let sizeKB = try payload.readUInt32LE(at: offset + 9)
        let kind: RemoteIntercomMediaKind
        let name: String
        switch rawKind {
        case 0, 0x41:
            kind = .recording; name = String(format: "FILE%04d.MOV", fileNum)
        case 1, 0x4a:
            kind = .picture; name = String(format: "PICT%04d.JPG", fileNum)
        case 2, 0x53:
            kind = .emergency; name = String(format: "SOS%04d.MOV", fileNum)
        default:
            kind = .unknown; name = String(format: "FILE%04d.BIN", fileNum)
        }
        return RemoteIntercomMediaItem(
            listingIndex: listingIndex,
            fileNum: fileNum,
            name: name,
            kind: kind,
            timestamp: timestamp,
            sizeBytes: UInt64(sizeKB) * 1_024
        )
    }
}

struct RetryPolicy: Sendable {
    let maxAttempts: Int
    let delays: [Duration]

    static let connection = RetryPolicy(maxAttempts: 3, delays: [.milliseconds(250), .seconds(1)])
}

struct RetryClock: Sendable {
    let sleep: @Sendable (Duration) async throws -> Void
    static let continuous = RetryClock(sleep: { try await Task.sleep(for: $0) })
}

enum DeviceConnectionState: Equatable, Sendable {
    case disconnected
    case connecting(attempt: Int)
    case retrying(attempt: Int)
    case connected(status: String)
    case failed(message: String)

    var isBusy: Bool {
        switch self { case .connecting, .retrying: true; default: false }
    }

    var displayText: String {
        switch self {
        case .disconnected: L10n.text("Disconnected")
        case let .connecting(attempt): L10n.format("Connecting, attempt %d", attempt)
        case let .retrying(attempt): L10n.format("Retrying, attempt %d", attempt)
        case let .connected(status): L10n.format("Connected · %@", status)
        case .failed: L10n.text("Connection failed")
        }
    }
}

@MainActor
final class DeviceRepository: ObservableObject {
    @Published private(set) var state: DeviceConnectionState = .disconnected
    private let client: any DeviceClient
    let storageReader: DeviceStorageReader
    private let retryPolicy: RetryPolicy
    private let clock: RetryClock
    private var connectionTask: Task<Void, Never>?

    init(client: any DeviceClient, retryPolicy: RetryPolicy = .connection, clock: RetryClock = .continuous) {
        self.client = client
        self.storageReader = DeviceStorageReader(client: client)
        self.retryPolicy = retryPolicy
        self.clock = clock
    }

    static func live() -> DeviceRepository {
        DeviceRepository(client: GPSocketClient(transport: NetworkGPSocketTransport()))
    }

    func connect() async {
        connectionTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runConnection()
        }
        connectionTask = task
        await task.value
    }

    private func runConnection() async {
        guard retryPolicy.maxAttempts > 0 else { state = .failed(message: L10n.text("No connection attempts configured")); return }
        for attempt in 1...retryPolicy.maxAttempts {
            guard !Task.isCancelled else { state = .disconnected; return }
            state = attempt == 1 ? .connecting(attempt: attempt) : .retrying(attempt: attempt)
            do {
                let response = try await client.request(group: 0, command: 3, payload: Data())
                guard !Task.isCancelled else { state = .disconnected; return }
                if client is GPSocketClient {
                    _ = try? await client.request(group: 0, command: 0, payload: Data([0]))
                    _ = try? await client.request(group: 0, command: 4, payload: Data())
                }
                let status = String(data: response.trimmingTrailingNUL, encoding: .utf8) ?? response.trimmingTrailingNUL.settingBytesDisplayValue
                let redactedStatus = Self.redactStatus(status)
                state = .connected(status: redactedStatus.isEmpty ? L10n.text("ready") : redactedStatus)
                return
            } catch is CancellationError {
                state = .disconnected
                return
            } catch {
                guard attempt < retryPolicy.maxAttempts else {
                    state = .failed(message: L10n.text("Unable to connect to R1-Plus"))
                    return
                }
                guard !retryPolicy.delays.isEmpty else {
                    state = .failed(message: L10n.text("Unable to connect to R1-Plus"))
                    return
                }
                let delay = retryPolicy.delays[min(attempt - 1, retryPolicy.delays.count - 1)]
                do { try await clock.sleep(delay) }
                catch { state = .disconnected; return }
            }
        }
    }

    func cancel() {
        connectionTask?.cancel()
        connectionTask = nil
        state = .disconnected
    }

    private static func redactStatus(_ status: String) -> String {
        let pattern = #"(?im)(\b(?:wifi[_ -]?)?(?:password|passwd|pwd|psk)\b\s*[:=]\s*)([^\r\n,;]+)"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return status }
        let range = NSRange(status.startIndex..<status.endIndex, in: status)
        return expression.stringByReplacingMatches(in: status, range: range, withTemplate: "$1\(SettingPolicy.redacted)")
    }
}
