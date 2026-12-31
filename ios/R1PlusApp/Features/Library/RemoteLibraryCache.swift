import Foundation

struct RemoteLibraryCache {
    private struct Entry: Codable {
        let listingIndex: Int
        let fileNum: UInt16
        let name: String
        let kind: String
        let timestamp: TimeInterval
        let sizeBytes: UInt64
    }

    private static let fileURL: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("R1PlusApp/remote-listing-v2.json")
    }()

    static func save(_ items: [RemoteIntercomMediaItem]) {
        let entries = items.map { item in
            Entry(
                listingIndex: item.listingIndex,
                fileNum: item.fileNum,
                name: item.name,
                kind: kindString(item.kind),
                timestamp: item.timestamp.timeIntervalSince1970,
                sizeBytes: item.sizeBytes
            )
        }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(entries)
            try data.write(to: fileURL, options: [.atomic])
        } catch {
            // Cache is best-effort.
        }
    }

    static func load() -> [RemoteIntercomMediaItem] {
        guard let data = try? Data(contentsOf: fileURL),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries.map { entry in
            RemoteIntercomMediaItem(
                listingIndex: entry.listingIndex,
                fileNum: entry.fileNum,
                name: entry.name,
                kind: kind(named: entry.kind),
                timestamp: Date(timeIntervalSince1970: entry.timestamp),
                sizeBytes: entry.sizeBytes
            )
        }
    }

    private static func kindString(_ kind: RemoteIntercomMediaKind) -> String {
        switch kind {
        case .recording: "recording"
        case .picture: "picture"
        case .emergency: "emergency"
        case .unknown: "unknown"
        }
    }

    private static func kind(named value: String) -> RemoteIntercomMediaKind {
        switch value {
        case "recording": .recording
        case "picture": .picture
        case "emergency": .emergency
        default: .unknown
        }
    }
}
