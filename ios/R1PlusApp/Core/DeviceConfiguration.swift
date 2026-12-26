import Foundation

enum SettingCategory: String, CaseIterable, Codable, Equatable, Sendable {
    case record
    case capture
    case system

    var title: String {
        switch self {
        case .record: L10n.text("Record")
        case .capture: L10n.text("Capture")
        case .system: L10n.text("System")
        }
    }
}

struct SettingDescriptor: Equatable, Sendable {
    let id: UInt32
    let title: String
    let helpKey: String
    let category: SettingCategory
    let isWritable: Bool

    func help(locale: Locale = .current) -> String {
        L10n.text(helpKey, locale: locale)
    }
}

struct SettingPolicy {
    static let formatID: UInt32 = 0x207
    static let wifiNameID: UInt32 = 0x300
    static let wifiPasswordID: UInt32 = 0x301
    static let wifiIDs: Set<UInt32> = [wifiNameID, wifiPasswordID]
    static let redacted = "[REDACTED]"

    static let cameraDescriptors: [SettingDescriptor] = [
        descriptor(0x000, "Video resolution", "setting.help.videoResolution", .record),
        descriptor(0x001, "Exposure", "setting.help.exposure", .record),
        descriptor(0x002, "Motion detection", "setting.help.motionDetection", .record),
        descriptor(0x003, "Loop recording", "setting.help.loopRecording", .record),
        descriptor(0x004, "Wide dynamic range", "setting.help.wideDynamicRange", .record),
        descriptor(0x005, "Recording audio", "setting.help.recordingAudio", .record),
        descriptor(0x006, "Date stamp", "setting.help.dateStamp", .record),
        descriptor(0x007, "G-Sensor", "setting.help.gSensor", .record),
        descriptor(0x100, "Photo resolution", "setting.help.photoResolution", .capture),
        descriptor(0x102, "Photo quality", "setting.help.photoQuality", .capture),
        descriptor(0x103, "Sequence", "setting.help.sequence", .capture),
        descriptor(0x104, "Sharpness", "setting.help.sharpness", .capture),
        descriptor(0x105, "ISO", "setting.help.iso", .capture),
        descriptor(0x106, "Anti-shaking", "setting.help.antiShaking", .capture),
        descriptor(0x108, "White balance", "setting.help.whiteBalance", .capture),
        descriptor(0x200, "Frequency", "setting.help.frequency", .system),
        descriptor(0x204, "Beep sound", "setting.help.beepSound", .system),
        descriptor(0x205, "Date format", "setting.help.dateFormat", .system),
        descriptor(0x209, "Version", "setting.help.version", .system, isWritable: false)
    ]

    static let cameraWritableIDs: Set<UInt32> = Set(cameraDescriptors.filter(\.isWritable).map(\.id))

    static func descriptor(for id: UInt32) -> SettingDescriptor? {
        cameraDescriptors.first { $0.id == id }
    }

    static func exposedSettings(from menu: [DeviceSetting]) -> [DeviceSetting] {
        var byID: [UInt32: DeviceSetting] = [:]
        for setting in menu where byID[setting.id] == nil { byID[setting.id] = setting }
        return cameraDescriptors.compactMap { descriptor in
            guard let setting = byID[descriptor.id] else { return nil }
            return DeviceSetting(id: descriptor.id, name: descriptor.title, options: setting.options)
        }
    }

    private static func descriptor(
        _ id: UInt32,
        _ title: String,
        _ helpKey: String,
        _ category: SettingCategory,
        isWritable: Bool = true
    ) -> SettingDescriptor {
        SettingDescriptor(
            id: id,
            title: L10n.text(title),
            helpKey: helpKey,
            category: category,
            isWritable: isWritable
        )
    }
}

struct DeviceConfiguration: Sendable, CustomStringConvertible {
    private let values: [UInt32: Data]

    init(values: [UInt32: Data]) { self.values = values }

    func displayValue(for id: UInt32) -> String? {
        guard let value = values[id] else { return nil }
        if id == SettingPolicy.wifiPasswordID { return SettingPolicy.redacted }
        return value.settingBytesDisplayValue
    }

    var description: String {
        values.keys.sorted().map { id in
            "0x\(String(id, radix: 16)): \(displayValue(for: id) ?? "")"
        }.joined(separator: ", ")
    }
}

extension Data {
    var trimmingTrailingNUL: Data {
        guard let lastNonNUL = lastIndex(where: { $0 != 0 }) else { return Data() }
        return self[...lastNonNUL]
    }

    var settingBytesDisplayValue: String {
        let trimmed = trimmingTrailingNUL
        if let value = String(data: trimmed, encoding: .utf8) { return value }
        return "0x" + trimmed.map { String(format: "%02x", $0) }.joined()
    }
}
