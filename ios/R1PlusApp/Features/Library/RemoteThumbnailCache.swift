import Foundation

enum RemoteThumbnailCache {
    private static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("R1PlusThumbnails-v2", isDirectory: true)
    }()

    static func thumbnail(fileNum: UInt16) -> Data? {
        let url = directory.appendingPathComponent("\(fileNum).jpg")
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return data
    }

    static func remove(fileNum: UInt16) {
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("\(fileNum).jpg"))
    }

    static func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    static func store(_ data: Data, fileNum: UInt16) {
        guard !data.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent("\(fileNum).jpg")
            try data.write(to: url, options: [.atomic])
        } catch {
            // Cache is best-effort; network fetch remains the source of truth.
        }
    }
}
