import AVFoundation
import Foundation
import UIKit

enum RemoteIntercomMediaKind: Equatable, Sendable {
    case recording
    case picture
    case emergency
    case unknown
}

struct RemoteIntercomMediaItem: Identifiable, Equatable, Sendable {
    let listingIndex: Int
    let fileNum: UInt16
    let name: String
    let kind: RemoteIntercomMediaKind
    let timestamp: Date
    let sizeBytes: UInt64

    var id: String { "r1plus-\(fileNum)-\(name)" }
    var sourceLabel: String { "R1-Plus" }
    var fileExtensionByte: UInt8 {
        switch kind {
        case .recording: 0x41
        case .picture: 0x4A
        case .emergency: 0x53
        case .unknown: 0x41
        }
    }
}

enum IntercomDownloadUIState: Equatable, Sendable {
    case downloading(progress: Double?)
    case failed(message: String)
}

enum LibraryMediaItem: Identifiable, Equatable, Sendable {
    case local(LocalMediaItem)
    case remote(RemoteIntercomMediaItem)

    var id: String {
        switch self {
        case let .local(item): "local-\(item.id)"
        case let .remote(item): item.id
        }
    }

    var capturedAt: Date {
        switch self {
        case let .local(item): item.capturedAt
        case let .remote(item): item.timestamp
        }
    }

    var sourceLabel: String {
        switch self {
        case .local: L10n.text("This iPhone")
        case let .remote(item): item.sourceLabel
        }
    }
}

struct LocalMediaItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let capturedAt: Date
    let duration: TimeInterval
    let origin: MediaOrigin
    let fileURL: URL

    init(
        id: String? = nil,
        title: String,
        capturedAt: Date,
        duration: TimeInterval,
        origin: MediaOrigin = .localCapture,
        fileURL: URL = URL(fileURLWithPath: "/dev/null")
    ) {
        self.id = id ?? fileURL.path
        self.title = title
        self.capturedAt = capturedAt
        self.duration = duration
        self.origin = origin
        self.fileURL = fileURL
    }
}

enum LibraryPhase: Equatable, Sendable { case loading, empty, content, error }
enum MediaOrigin: Equatable, Sendable { case localCapture }

enum LocalMediaKind: Equatable, Sendable {
    case stillImage
    case video

    init?(pathExtension: String) {
        switch pathExtension.lowercased() {
        case "jpg", "jpeg", "mjpeg": self = .stillImage
        case "mov", "mp4", "m4v": self = .video
        default: return nil
        }
    }
}

enum LibraryPresentation: String, CaseIterable, Sendable {
    case list
    case smallGrid
    case mediumGrid
    case largeGrid

    func localizedName(locale: Locale = .current) -> String {
        switch self {
        case .list: L10n.text("List", locale: locale)
        case .smallGrid: L10n.text("Small grid", locale: locale)
        case .mediumGrid: L10n.text("Medium grid", locale: locale)
        case .largeGrid: L10n.text("Large grid", locale: locale)
        }
    }

    var accessibilityName: String { localizedName() }

    var columnCount: Int? {
        switch self {
        case .list: nil
        case .smallGrid: 5
        case .mediumGrid: 4
        case .largeGrid: 3
        }
    }

    var systemImage: String {
        switch self {
        case .list: "list.bullet"
        case .smallGrid: "square.grid.4x3.fill"
        case .mediumGrid: "square.grid.3x3.fill"
        case .largeGrid: "square.grid.2x2.fill"
        }
    }
}

struct LibraryPresentationStore: @unchecked Sendable {
    private static let key = "library.presentation"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func load() -> LibraryPresentation {
        guard let rawValue = defaults.string(forKey: Self.key),
              let value = LibraryPresentation(rawValue: rawValue) else { return .smallGrid }
        return value
    }

    func save(_ presentation: LibraryPresentation) {
        defaults.set(presentation.rawValue, forKey: Self.key)
    }
}

struct LocalMediaDateFormatter {
    static func title(
        for date: Date,
        calendar: Calendar = .current,
        locale: Locale = .current,
        timeZone: TimeZone = .current
    ) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }
}

struct LibraryDay: Identifiable, Equatable, Sendable {
    let date: Date
    let label: String
    let items: [LibraryMediaItem]
    var id: Date { date }
}

struct LibraryDayGrouping {
    static func groups(
        items: [LocalMediaItem],
        calendar: Calendar = .current,
        locale: Locale = .current,
        now: Date = .now
    ) -> [LibraryDay] {
        groups(localItems: items, remoteItems: [], calendar: calendar, locale: locale, now: now)
    }

    static func groups(
        localItems: [LocalMediaItem],
        remoteItems: [RemoteIntercomMediaItem],
        calendar: Calendar = .current,
        locale: Locale = .current,
        now: Date = .now
    ) -> [LibraryDay] {
        let items = localItems.map(LibraryMediaItem.local) + remoteItems.map(LibraryMediaItem.remote)
        let grouped = Dictionary(grouping: items) { calendar.startOfDay(for: $0.capturedAt) }
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today)
        return grouped.keys.sorted(by: >).map { date in
            let label: String
            if date == today {
                label = L10n.text("Today", locale: locale)
            } else if date == yesterday {
                label = L10n.text("Yesterday", locale: locale)
            } else {
                let formatter = DateFormatter()
                formatter.calendar = calendar
                formatter.locale = locale
                formatter.timeZone = calendar.timeZone
                formatter.setLocalizedDateFormatFromTemplate("d MMM")
                label = formatter.string(from: date)
            }
            return LibraryDay(date: date, label: label, items: grouped[date, default: []].sorted { $0.capturedAt > $1.capturedAt })
        }
    }
}

struct LibraryThumbnailGenerator {
    private static let maximumPixelSize: CGFloat = 640
    private static let timeout: Duration = .seconds(3)

    static func thumbnail(for item: LocalMediaItem) async -> Data? {
        guard let kind = LocalMediaKind(pathExtension: item.fileURL.pathExtension) else { return nil }
        switch kind {
        case .stillImage:
            guard !Task.isCancelled else { return nil }
            return try? Data(contentsOf: item.fileURL, options: [.mappedIfSafe])
        case .video:
            return await videoThumbnail(for: item.fileURL)
        }
    }

    private static func videoThumbnail(for URL: URL) async -> Data? {
        let asset = AVURLAsset(url: URL)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximumPixelSize, height: maximumPixelSize)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        return await withTaskGroup(of: Data?.self) { group in
            group.addTask {
                await withTaskCancellationHandler {
                    do {
                        let result = try await generator.image(at: .zero)
                        guard !Task.isCancelled else { return nil }
                        return UIImage(cgImage: result.image).jpegData(compressionQuality: 0.78)
                    } catch {
                        return nil
                    }
                } onCancel: {
                    generator.cancelAllCGImageGeneration()
                }
            }
            group.addTask {
                do { try await Task.sleep(for: timeout) } catch { return nil }
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            generator.cancelAllCGImageGeneration()
            return result
        }
    }
}

actor LibraryThumbnailCache {
    static let shared = LibraryThumbnailCache()
    typealias Generator = @Sendable (LocalMediaItem) async -> Data?

    private let generate: Generator
    private var cache: [String: Data] = [:]
    private var tasks: [String: Task<Data?, Never>] = [:]

    init(generate: @escaping Generator = LibraryThumbnailGenerator.thumbnail) {
        self.generate = generate
    }

    func remove(id: String) {
        cache[id] = nil
        tasks[id]?.cancel()
        tasks[id] = nil
    }

    func thumbnail(for item: LocalMediaItem) async -> Data? {
        if let cached = cache[item.id] { return cached }
        let task: Task<Data?, Never>
        if let current = tasks[item.id] {
            task = current
        } else {
            task = Task { await generate(item) }
            tasks[item.id] = task
        }
        return await withTaskCancellationHandler {
            let data = await task.value
            tasks[item.id] = nil
            guard !Task.isCancelled, let data else { return nil }
            cache[item.id] = data
            return data
        } onCancel: {
            task.cancel()
        }
    }
}

enum LibraryState: Equatable, Sendable {
    case loading
    case empty
    case content([LocalMediaItem])
    case contentWithRemote(local: [LocalMediaItem], remote: [RemoteIntercomMediaItem])
    case error(message: String)

    static let initial = LibraryState.loading

    static func compose(local: LibraryState, remote: [RemoteIntercomMediaItem]) -> LibraryState {
        guard !remote.isEmpty else {
            switch local {
            case let .contentWithRemote(items, _): return items.isEmpty ? .empty : .content(items)
            default: return local
            }
        }
        switch local {
        case let .content(items), let .contentWithRemote(items, _):
            return .contentWithRemote(local: items, remote: remote)
        case .loading, .empty, .error:
            return .contentWithRemote(local: [], remote: remote)
        }
    }

    var remoteItems: [RemoteIntercomMediaItem] {
        if case let .contentWithRemote(_, remote) = self { return remote }
        return []
    }

    var phase: LibraryPhase {
        switch self {
        case .loading: .loading
        case .empty: .empty
        case .content, .contentWithRemote: .content
        case .error: .error
        }
    }
}

enum LocalStorageUsage: Equatable, Sendable {
    case available(fileCount: Int, totalBytes: UInt64)
    case unavailable

    func formatted(locale: Locale = .current) -> String {
        switch self {
        case .unavailable:
            return L10n.text("Unavailable", locale: locale)
        case let .available(fileCount, totalBytes):
            let size: String
            if totalBytes == 0 {
                size = "0 MB"
            } else if totalBytes < 1_048_576 {
                size = "\((totalBytes + 1_023) / 1_024) KB"
            } else {
                let formatter = NumberFormatter()
                formatter.locale = locale
                formatter.numberStyle = .decimal
                formatter.minimumFractionDigits = 0
                formatter.maximumFractionDigits = 1
                let megabytes = Double(totalBytes) / 1_048_576
                size = "\(formatter.string(from: NSNumber(value: megabytes)) ?? String(format: "%.1f", megabytes)) MB"
            }
            return L10n.format(
                fileCount == 1 ? "%1$d file · %2$@" : "%1$d files · %2$@",
                fileCount,
                size,
                locale: locale
            )
        }
    }
}

struct LocalMediaLibrary: Sendable {
    static let maximumUsageFileCount = 10_000
    let directory: URL

    func storageUsage() -> LocalStorageUsage {
        do {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                return .unavailable
            }
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            let URLs = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            )
            var count = 0
            var inspectedCount = 0
            var bytes: UInt64 = 0
            for URL in URLs {
                inspectedCount += 1
                guard inspectedCount <= Self.maximumUsageFileCount else { return .unavailable }
                let values = try URL.resourceValues(forKeys: keys)
                guard values.isRegularFile == true,
                      values.isSymbolicLink != true,
                      URL.standardizedFileURL.deletingLastPathComponent() == directory.standardizedFileURL,
                      LocalMediaKind(pathExtension: URL.pathExtension) != nil else { continue }
                guard let fileSize = values.fileSize, fileSize >= 0 else { return .unavailable }
                let (sum, overflow) = bytes.addingReportingOverflow(UInt64(fileSize))
                guard !overflow else { return .unavailable }
                bytes = sum
                count += 1
            }
            return .available(fileCount: count, totalBytes: bytes)
        } catch {
            return .unavailable
        }
    }

    func scan() -> LibraryState {
        do {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) else { return .empty }
            guard isDirectory.boolValue else { return .error(message: L10n.text("The app media directory is unavailable.")) }
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .creationDateKey, .contentModificationDateKey]
            let URLs = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
            let items = try URLs.compactMap { URL -> LocalMediaItem? in
                let values = try URL.resourceValues(forKeys: keys)
                guard values.isRegularFile == true,
                      values.isSymbolicLink != true,
                      URL.standardizedFileURL.deletingLastPathComponent() == directory.standardizedFileURL,
                      LocalMediaKind(pathExtension: URL.pathExtension) != nil else { return nil }
                let capturedAt = values.creationDate ?? values.contentModificationDate ?? .distantPast
                return LocalMediaItem(
                    id: URL.path,
                    title: LocalMediaDateFormatter.title(for: capturedAt),
                    capturedAt: capturedAt,
                    duration: 0,
                    fileURL: URL
                )
            }.sorted { $0.capturedAt > $1.capturedAt }
            return items.isEmpty ? .empty : .content(items)
        } catch {
            return .error(message: L10n.text("The app's local media directory could not be read."))
        }
    }
}
