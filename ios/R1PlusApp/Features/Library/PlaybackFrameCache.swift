import Foundation

enum PlaybackFrameCache {
    private static let directory: URL = {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("R1PlusPlaybackFrames", isDirectory: true)
    }()

    private static func framesURL(_ fileNum: Int) -> URL {
        directory.appendingPathComponent("\(fileNum).frames")
    }

    private static func completeURL(_ fileNum: Int) -> URL {
        directory.appendingPathComponent("\(fileNum).complete")
    }

    static func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    static func hasComplete(fileNum: Int) -> Bool {
        FileManager.default.fileExists(atPath: completeURL(fileNum).path)
    }

    static func load(fileNum: Int) -> [(data: Data, offset: TimeInterval)]? {
        guard hasComplete(fileNum: fileNum),
              let raw = try? Data(contentsOf: framesURL(fileNum)),
              !raw.isEmpty else { return nil }
        var result: [(Data, TimeInterval)] = []
        var position = 0
        while position + 12 <= raw.count {
            let offset: Double = raw.withUnsafeBytes { pointer in
                let slice = UnsafeRawBufferPointer(rebasing: pointer[position..<position + 8])
                return Double(bitPattern: slice.loadUnaligned(as: UInt64.self))
            }
            let length: UInt32 = raw.withUnsafeBytes { pointer in
                let slice = UnsafeRawBufferPointer(rebasing: pointer[position + 8..<position + 12])
                return UInt32(littleEndian: slice.loadUnaligned(as: UInt32.self))
            }
            position += 12
            let count = Int(length)
            guard count > 0, position + count <= raw.count else { return nil }
            let data = raw.subdata(in: position..<(position + count))
            result.append((data, offset))
            position += count
        }
        guard position == raw.count, !result.isEmpty else { return nil }
        return result
    }

    static func save(fileNum: Int, frames: [(data: Data, offset: TimeInterval)]) {
        guard !frames.isEmpty else { return }
        var raw = Data()
        for frame in frames {
            var offset = frame.offset.bitPattern.littleEndian
            var length = UInt32(frame.data.count).littleEndian
            withUnsafeBytes(of: &offset) { raw.append(contentsOf: $0) }
            withUnsafeBytes(of: &length) { raw.append(contentsOf: $0) }
            raw.append(frame.data)
            if raw.count > 250 * 1_024 * 1_024 { return }
        }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try raw.write(to: framesURL(fileNum), options: [.atomic])
            try Data().write(to: completeURL(fileNum), options: [.atomic])
        } catch {
            // Cache is best-effort.
        }
    }

    static func remove(fileNum: Int) {
        try? FileManager.default.removeItem(at: framesURL(fileNum))
        try? FileManager.default.removeItem(at: completeURL(fileNum))
    }
}
