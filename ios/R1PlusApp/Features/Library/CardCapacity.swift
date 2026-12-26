import Foundation

enum CardCapacityOption: Int, CaseIterable, Identifiable, Sendable {
    case gb2 = 2, gb4 = 4, gb8 = 8, gb16 = 16, gb32 = 32, gb64 = 64
    case gb128 = 128, gb256 = 256, gb512 = 512, gb1024 = 1024, gb2048 = 2048

    var id: Int { rawValue }
    var bytes: UInt64 { UInt64(rawValue) * 1_000_000_000 }
    var label: String {
        if rawValue >= 1024 {
            return "\(rawValue / 1024) TB"
        }
        return "\(rawValue) GB"
    }

    static func label(forGB gb: Int) -> String {
        CardCapacityOption(rawValue: gb)?.label ?? "\(gb) GB"
    }

    static func bytes(forGB gb: Int) -> UInt64 {
        UInt64(max(0, gb)) * 1_000_000_000
    }
}

struct CardCapacityStore {
    static let key = "microSD.capacityGB"
    static let defaultGB = 64

    static func load(defaults: UserDefaults = .standard) -> Int {
        let value = defaults.integer(forKey: key)
        return CardCapacityOption(rawValue: value)?.rawValue ?? defaultGB
    }

    static func save(_ gb: Int, defaults: UserDefaults = .standard) {
        defaults.set(gb, forKey: key)
    }
}
