import Foundation
import XCTest
#if canImport(R1PlusApp)
@testable import R1PlusApp
#endif

private actor LibraryListingClient: DeviceClient {
    let count: Result<Data, Error>
    let pages: [UInt16: Result<Data, Error>]
    let playbackSwitch: Result<Data, Error>
    let recordRestore: Result<Data, Error>
    private(set) var requests: [(UInt8, UInt8, Data)] = []

    init(
        count: Result<Data, Error>,
        pages: [UInt16: Result<Data, Error>] = [:],
        playbackSwitch: Result<Data, Error> = .success(Data()),
        recordRestore: Result<Data, Error> = .success(Data())
    ) {
        self.count = count
        self.pages = pages
        self.playbackSwitch = playbackSwitch
        self.recordRestore = recordRestore
    }

    func request(group: UInt8, command: UInt8, payload: Data) async throws -> Data {
        requests.append((group, command, payload))
        if group == 0, command == 0, payload == Data([2]) { return try playbackSwitch.get() }
        if group == 0, command == 0, payload == Data([0]) { return try recordRestore.get() }
        if group == 3, command == 2, payload.isEmpty { return try count.get() }
        if group == 3, command == 3, payload.count == 3, payload[0] == 0 {
            let start = UInt16(payload[1]) | (UInt16(payload[2]) << 8)
            return try pages[start, default: .failure(LibraryListingError.failed)].get()
        }
        throw LibraryListingError.failed
    }

    func requestSnapshot() -> [(UInt8, UInt8, Data)] { requests }
}

private actor CancellingLibraryListingClient: DeviceClient {
    private(set) var requests: [(UInt8, UInt8, Data)] = []

    func request(group: UInt8, command: UInt8, payload: Data) async throws -> Data {
        requests.append((group, command, payload))
        if group == 0, command == 0, payload == Data([2]) { return Data() }
        if group == 0, command == 0, payload == Data([0]) { return Data() }
        if group == 3, command == 2, payload.isEmpty {
            try await Task.sleep(for: .seconds(30))
            return Data([0])
        }
        throw LibraryListingError.failed
    }

    func requestSnapshot() -> [(UInt8, UInt8, Data)] { requests }
}

private enum LibraryListingError: Error { case failed }

private func remotePage(entries: [(UInt8, UInt16, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt32)]) -> Data {
    var data = Data([UInt8(entries.count)])
    for (kind, number, year, month, day, hour, minute, second, sizeKB) in entries {
        data.append(kind)
        data.append(UInt8(truncatingIfNeeded: number))
        data.append(UInt8(truncatingIfNeeded: number >> 8))
        data.append(contentsOf: [year, month, day, hour, minute, second])
        data.append(UInt8(truncatingIfNeeded: sizeKB))
        data.append(UInt8(truncatingIfNeeded: sizeKB >> 8))
        data.append(UInt8(truncatingIfNeeded: sizeKB >> 16))
        data.append(UInt8(truncatingIfNeeded: sizeKB >> 24))
    }
    return data
}

final class LibraryStateTests: XCTestCase {
    func testProductionStartupContainsNoFakeMedia() {
        XCTAssertEqual(LibraryState.initial, .loading)
        XCTAssertNotEqual(LibraryState.initial.phase, .content)
    }

    func testScannerReadsOnlyItsConfiguredAppMediaDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let appMedia = root.appendingPathComponent("AppMedia", isDirectory: true)
        let foreignMedia = root.appendingPathComponent("Other", isDirectory: true)
        try FileManager.default.createDirectory(at: appMedia, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: foreignMedia, withIntermediateDirectories: true)
        try Data([0xff, 0xd8, 0xff, 0xd9]).write(to: appMedia.appendingPathComponent("local.jpg"))
        try Data([0xff, 0xd8, 0xff, 0xd9]).write(to: foreignMedia.appendingPathComponent("foreign.jpg"))
        defer { try? FileManager.default.removeItem(at: root) }

        let state = LocalMediaLibrary(directory: appMedia).scan()

        guard case let .content(items) = state else { return XCTFail("Expected one local item") }
        XCTAssertEqual(items.map(\.fileURL.lastPathComponent), ["local.jpg"])
        XCTAssertTrue(items.allSatisfy { $0.origin == .localCapture })
    }

    func testRepresentativeStatesCoverEveryLibraryPhase() {
        let states: [LibraryState] = [.loading, .empty, .content([LocalMediaItem(title: "capture.jpg", capturedAt: .distantPast, duration: 0)]), .error(message: "Local library could not be read.")]
        XCTAssertEqual(states.map(\.phase), [.loading, .empty, .content, .error])
    }

    func testScannerIncludesSupportedLocalCapturesAndSafeVideoExtensionsOnly() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["still.jpg", "legacy.mjpeg", "ride.MOV", "ride.mp4", "ride.m4v", "unsafe.avi", "note.txt"] {
            try Data([0x01]).write(to: root.appendingPathComponent(name))
        }

        guard case let .content(items) = LocalMediaLibrary(directory: root).scan() else {
            return XCTFail("Expected supported local media")
        }

        XCTAssertEqual(Set(items.map { $0.fileURL.pathExtension.lowercased() }), Set(["jpg", "mjpeg", "mov", "mp4", "m4v"]))
        XCTAssertTrue(items.allSatisfy { $0.fileURL.deletingLastPathComponent() == root })
    }

    func testLocalStorageUsageCountsOnlyDirectRegularSupportedMediaWithoutFollowingSymlinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let media = root.appendingPathComponent("Media", isDirectory: true)
        let nested = media.appendingPathComponent("Nested", isDirectory: true)
        let outside = root.appendingPathComponent("outside.mp4")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data(repeating: 1, count: 1_024).write(to: media.appendingPathComponent("one.jpg"))
        try Data(repeating: 2, count: 2_048).write(to: media.appendingPathComponent("two.MP4"))
        try Data(repeating: 3, count: 4_096).write(to: media.appendingPathComponent("ignore.txt"))
        try Data(repeating: 4, count: 8_192).write(to: nested.appendingPathComponent("nested.mov"))
        try Data(repeating: 5, count: 16_384).write(to: outside)
        try FileManager.default.createSymbolicLink(at: media.appendingPathComponent("linked.mp4"), withDestinationURL: outside)

        let usage = LocalMediaLibrary(directory: media).storageUsage()

        XCTAssertEqual(usage, .available(fileCount: 2, totalBytes: 3_072))
        XCTAssertEqual(usage.formatted(locale: Locale(identifier: "en")), "2 files · 3 KB")
    }

    func testLocalStorageUsageReportsEmptyAndUnavailableWithoutCreatingOrDeletingAnything() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("Missing", isDirectory: true)

        XCTAssertEqual(LocalMediaLibrary(directory: root).storageUsage(), .available(fileCount: 0, totalBytes: 0))
        XCTAssertEqual(LocalMediaLibrary(directory: missing).storageUsage(), .unavailable)
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing.path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testMediaTitleUsesLocalizedCaptureDateAndTime() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: -18_000)!
        let date = Date(timeIntervalSince1970: 1_735_815_840)
        let locale = Locale(identifier: "es_CL")

        let title = LocalMediaDateFormatter.title(for: date, calendar: calendar, locale: locale, timeZone: calendar.timeZone)

        let expected = DateFormatter()
        expected.calendar = calendar
        expected.locale = locale
        expected.timeZone = calendar.timeZone
        expected.dateStyle = .medium
        expected.timeStyle = .short
        XCTAssertEqual(title, expected.string(from: date))
    }

    func testDayGroupingUsesCurrentCalendarTimeZoneAcrossMidnight() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Santiago")!
        let locale = Locale(identifier: "es_CL")
        let first = try XCTUnwrap(calendar.date(from: DateComponents(year: 2025, month: 1, day: 2, hour: 23, minute: 59)))
        let second = try XCTUnwrap(calendar.date(from: DateComponents(year: 2025, month: 1, day: 3, hour: 0, minute: 1)))
        let items = [
            LocalMediaItem(title: "a", capturedAt: first, duration: 0),
            LocalMediaItem(title: "b", capturedAt: second, duration: 0)
        ]

        let groups = LibraryDayGrouping.groups(items: items, calendar: calendar, locale: locale, now: second)

        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.map(\.label), ["Hoy", "Ayer"])
        XCTAssertEqual(groups.map { $0.items.count }, [1, 1])
    }

    func testRemoteListingParsesLiveCountAndPageFixtureWithVerifiedPayload() async throws {
        let livePage = Data([0x01, 0x41, 0x01, 0x00, 0x18, 0x0a, 0x1d, 0x03, 0x0e, 0x02, 0xbc, 0x59, 0x00, 0x00])
        let client = LibraryListingClient(count: .success(Data([0x02, 0x00])), pages: [
            0: .success(livePage),
            1: .success(remotePage(entries: [(0x4a, 2, 24, 10, 29, 4, 15, 3, 1_024)]))
        ])

        let result = await DeviceStorageReader(client: client).readListing()
        let requests = await client.requestSnapshot()

        guard case let .available(items, usedBytes) = result else { return XCTFail("Expected remote listing") }
        XCTAssertEqual(items.map(\.name), ["FILE0001.MOV", "PICT0002.JPG"])
        XCTAssertEqual(items.map(\.kind), [.recording, .picture])
        XCTAssertEqual(items.map(\.fileNum), [1, 2])
        XCTAssertEqual(items.map(\.sizeBytes), [UInt64(22_972 * 1_024), UInt64(1_024 * 1_024)])
        XCTAssertEqual(usedBytes, UInt64(23_996 * 1_024))
        XCTAssertEqual(Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: items[0].timestamp), DateComponents(year: 2024, month: 10, day: 29, hour: 3, minute: 14, second: 2))
        XCTAssertEqual(requests.map { [$0.0, $0.1] }, [[0, 0], [3, 2], [3, 3], [3, 3], [0, 0]])
        XCTAssertEqual(requests.map(\.2), [Data([2]), Data(), Data([0, 0, 0]), Data([0, 1, 0]), Data([0])])
    }

    func testPlaybackListingReadsAll130EntriesAndRestoresRecordMode() async {
        typealias Entry = (UInt8, UInt16, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt32)
        var entries: [Entry] = []
        for index in 0..<130 {
            entries.append((0x41, UInt16(index + 1), 24, 10, 29, 3, UInt8(index % 60), 2, UInt32(index + 1)))
        }
        var pages: [UInt16: Result<Data, Error>] = [:]
        for start in stride(from: 0, to: entries.count, by: 16) {
            pages[UInt16(start)] = .success(remotePage(entries: Array(entries[start..<min(start + 16, entries.count)])))
        }
        let client = LibraryListingClient(count: .success(Data([0x82, 0x00])), pages: pages)

        let result = await DeviceStorageReader(client: client).readListing()
        let requests = await client.requestSnapshot()

        guard case let .available(items, _) = result else { return XCTFail("Expected complete playback listing") }
        XCTAssertEqual(items.count, 130)
        XCTAssertEqual(items.first?.fileNum, 1)
        XCTAssertEqual(items.last?.fileNum, 130)
        XCTAssertEqual(requests.first?.2, Data([2]))
        XCTAssertEqual(requests.last?.2, Data([0]))
        XCTAssertEqual(requests.filter { $0.0 == 3 && $0.1 == 3 }.count, 9)
    }

    func testPlaybackListingFailsClosedAndRestoresAfterSwitchReadOrRestoreFailure() async {
        let switchFailure = LibraryListingClient(
            count: .success(Data([0])),
            playbackSwitch: .failure(LibraryListingError.failed)
        )
        let readFailure = LibraryListingClient(count: .failure(LibraryListingError.failed))
        let restoreFailure = LibraryListingClient(
            count: .success(Data([0])),
            recordRestore: .failure(LibraryListingError.failed)
        )

        let switchResult = await DeviceStorageReader(client: switchFailure).readListing()
        let readResult = await DeviceStorageReader(client: readFailure).readListing()
        let restoreResult = await DeviceStorageReader(client: restoreFailure).readListing()
        let switchRequests = await switchFailure.requestSnapshot()
        let readRequests = await readFailure.requestSnapshot()
        let restoreRequests = await restoreFailure.requestSnapshot()
        XCTAssertEqual(switchResult, .unavailable)
        XCTAssertEqual(readResult, .unavailable)
        guard case .available = restoreResult else { return XCTFail("Expected listing despite restore failure") }
        XCTAssertEqual(switchRequests.map(\.2), [Data([2]), Data([0])])
        XCTAssertEqual(readRequests.map(\.2), [Data([2]), Data(), Data([0])])
        XCTAssertEqual(restoreRequests.map(\.2), [Data([2]), Data(), Data([0]), Data([0]), Data([0])])
    }

    func testGenericStorageReadReusesSuccessfulPlaybackListingWithoutAnotherModeSwitch() async {
        let client = LibraryListingClient(
            count: .success(Data([1])),
            pages: [0: .success(remotePage(entries: [(0x41, 1, 24, 10, 29, 3, 14, 2, 2_048)]))]
        )
        let reader = DeviceStorageReader(client: client)
        guard case .available = await reader.readListing() else {
            return XCTFail("Expected playback listing")
        }
        let requestsBeforeRead = await client.requestSnapshot()

        let verification = await reader.read()
        let requestsAfterRead = await client.requestSnapshot()

        XCTAssertEqual(verification, .accessible(fileCount: 1, usedBytes: 2_048 * 1_024))
        XCTAssertEqual(requestsAfterRead.count, requestsBeforeRead.count)
        XCTAssertEqual(requestsAfterRead.filter { $0.0 == 0 && $0.1 == 0 }.map(\.2), [Data([2]), Data([0])])
    }

    func testPlaybackListingCancellationRestoresRecordModeBeforeReturning() async {
        let client = CancellingLibraryListingClient()
        let task = Task { await DeviceStorageReader(client: client).readListing() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while clock.now < deadline {
            if await client.requestSnapshot().contains(where: { $0.0 == 3 && $0.1 == 2 }) { break }
            await Task.yield()
        }

        task.cancel()
        let result = await task.value
        XCTAssertEqual(result, .unavailable)
        let requests = await client.requestSnapshot()
        XCTAssertEqual(requests.first?.2, Data([2]))
        XCTAssertEqual(requests.last?.2, Data([0]))
    }

    func testRemoteKindNameMappingAndCombinedDaySelectionPreferAvailableNewestDay() async throws {
        let page = remotePage(entries: [
            (0x41, 1, 24, 10, 29, 3, 14, 2, 1),
            (0x4a, 2, 24, 10, 29, 3, 15, 2, 2),
            (0x53, 3, 24, 10, 29, 3, 16, 2, 3),
            (0x58, 4, 24, 10, 29, 3, 17, 2, 4)
        ])
        let client = LibraryListingClient(count: .success(Data([4])), pages: [0: .success(page)])
        guard case let .available(items, _) = await DeviceStorageReader(client: client).readListing() else {
            return XCTFail("Expected mapped listing")
        }

        XCTAssertEqual(items.map(\.name), ["FILE0001.MOV", "PICT0002.JPG", "SOS0003.MOV", "FILE0004.BIN"])
        XCTAssertEqual(items.map(\.kind), [.recording, .picture, .emergency, .unknown])
        let state = LibraryState.compose(local: .empty, remote: items)
        XCTAssertEqual(state.remoteItems, items)
        let groups = LibraryDayGrouping.groups(localItems: [], remoteItems: items, calendar: Calendar(identifier: .gregorian), locale: Locale(identifier: "en"), now: .now)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].items.count, 4)
        XCTAssertTrue(groups[0].items.allSatisfy { $0.sourceLabel == "R1-Plus" })
    }

    func testRemoteListingFailsClosedForMalformedStrideDateCountCapPageCapAndFailure() async {
        let invalidDate = remotePage(entries: [(0x41, 1, 24, 13, 29, 3, 14, 2, 1)])
        let malformedStride = Data([1, 0x41])
        let cases: [LibraryListingClient] = [
            LibraryListingClient(count: .success(Data([1])), pages: [0: .success(malformedStride)]),
            LibraryListingClient(count: .success(Data([1, 0, 0]))),
            LibraryListingClient(count: .success(Data([0xf5, 0x01]))),
            LibraryListingClient(count: .success(Data([65])), pages: Dictionary(uniqueKeysWithValues: (0..<64).map { (UInt16($0), .success(remotePage(entries: [(0x41, UInt16($0), 24, 1, 1, 0, 0, 0, 1)]))) })),
            LibraryListingClient(count: .failure(LibraryListingError.failed))
        ]

        for client in cases {
            let result = await DeviceStorageReader(client: client).readListing()
            XCTAssertEqual(result, .unavailable)
        }
        let skipped = LibraryListingClient(count: .success(Data([1])), pages: [0: .success(invalidDate)])
        let skippedResult = await DeviceStorageReader(client: skipped).readListing()
        XCTAssertEqual(skippedResult, .available(items: [], usedBytes: 0))
    }

    func testPresentationPreferenceRoundTripsAndMapsSemanticNamesToExactColumns() {
        let suite = "LibraryStateTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LibraryPresentationStore(defaults: defaults)

        for presentation in LibraryPresentation.allCases {
            store.save(presentation)
            XCTAssertEqual(store.load(), presentation)
        }
        XCTAssertEqual(LibraryPresentation.allCases.map { $0.localizedName(locale: Locale(identifier: "es")) }, ["Lista", "Cuadrícula chica", "Cuadrícula mediana", "Cuadrícula grande"])
        XCTAssertEqual(LibraryPresentation.allCases.map(\.columnCount), [nil, 5, 4, 3])
        XCTAssertEqual(LibraryPresentation.smallGrid.systemImage, "square.grid.4x3.fill")
        XCTAssertEqual(LibraryPresentation.largeGrid.systemImage, "square.grid.2x2.fill")
    }

    func testThumbnailCancellationFailureAndSuccessNeverCreateMediaFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let URL = root.appendingPathComponent("ride.mp4")
        try Data([0x00]).write(to: URL)
        let item = LocalMediaItem(title: "ride", capturedAt: .now, duration: 0, fileURL: URL)
        let before = try FileManager.default.contentsOfDirectory(atPath: root.path)

        let failed = LibraryThumbnailCache(generate: { _ in nil })
        let failedResult = await failed.thumbnail(for: item)
        XCTAssertNil(failedResult)

        let cancelled = LibraryThumbnailCache(generate: { _ in
            try? await Task.sleep(for: .seconds(5))
            return Data([0x01])
        })
        let task = Task { await cancelled.thumbnail(for: item) }
        task.cancel()
        let cancelledResult = await task.value
        XCTAssertNil(cancelledResult)

        let successful = LibraryThumbnailCache(generate: { _ in Data([0x02]) })
        let generated = await successful.thumbnail(for: item)
        let cached = await successful.thumbnail(for: item)
        XCTAssertEqual(generated, Data([0x02]))
        XCTAssertEqual(cached, Data([0x02]))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), before)
    }
}
