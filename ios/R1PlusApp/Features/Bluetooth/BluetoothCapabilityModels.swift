import Foundation

struct BluetoothProbePolicy: Sendable {
    enum Validation: Equatable {
        case allowed
        case rejectedUserStartRequired
        case rejectedInvalidTimeout
    }

    let userInitiated: Bool
    let timeout: Duration

    var validation: Validation {
        guard userInitiated else { return .rejectedUserStartRequired }
        guard timeout > .zero else { return .rejectedInvalidTimeout }
        return .allowed
    }
}

enum BluetoothEvidenceClassification: Equatable, Sendable {
    case appAccessibleServiceAdvertisement
    case classicAudioProfileKnowledge
}

enum ClassicBluetoothProfile: String, CaseIterable, Sendable {
    case hfp = "HFP"
    case a2dp = "A2DP"
    case avrcp = "AVRCP"
}

struct BluetoothDiscoveryCandidate: Equatable, Sendable {
    let token: UUID
    let displayName: String?
    let advertisedServiceUUIDs: [String]

    init(token: UUID, displayName: String?, advertisedServiceUUIDs: [String]) {
        self.token = token
        self.displayName = displayName
        self.advertisedServiceUUIDs = Array(Set(advertisedServiceUUIDs.map(BluetoothBatteryPolicy.normalizedUUID))).sorted()
    }

    var offersStandardBatteryService: Bool {
        advertisedServiceUUIDs.contains(BluetoothBatteryPolicy.batteryServiceUUID)
    }

    var safeDisplayName: String {
        let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? L10n.text("Compatible BLE peripheral") : name
    }
}

struct BluetoothCandidateLease: Equatable, Sendable {
    let candidate: BluetoothDiscoveryCandidate
    let generation: UUID

    init(candidate: BluetoothDiscoveryCandidate, generation: UUID = UUID()) {
        self.candidate = candidate
        self.generation = generation
    }

    func isCurrent(candidate: BluetoothDiscoveryCandidate, generation: UUID) -> Bool {
        self.candidate == candidate && self.generation == generation
    }
}

enum BluetoothBatteryPolicy {
    static let batteryServiceUUID = "180F"
    static let batteryLevelCharacteristicUUID = "2A19"
    static let candidateLifetime: TimeInterval = 30

    static func normalizedUUID(_ value: String) -> String {
        let upper = value.uppercased()
        let suffix = "-0000-1000-8000-00805F9B34FB"
        if upper.hasPrefix("0000"), upper.hasSuffix(suffix), upper.count == 36 {
            return String(upper.dropFirst(4).prefix(4))
        }
        return upper
    }

    static func parseBatteryLevel(_ data: Data) -> Int? {
        guard data.count == 1, let byte = data.first, byte <= 100 else { return nil }
        return Int(byte)
    }

    static func isCandidateCurrent(discoveredAt: Date, now: Date = Date(), lifetime: TimeInterval = candidateLifetime) -> Bool {
        let age = now.timeIntervalSince(discoveredAt)
        return age >= 0 && age <= lifetime
    }
}

enum BluetoothBatteryState: Equatable, Sendable {
    case notAvailable
    case compatibleServiceFound
    case reading
    case percentage(Int)
    case failed(String)
    case cancelled

    func displayText(locale: Locale = .current) -> String {
        switch self {
        case .notAvailable:
            L10n.text("Battery percentage is unavailable because iOS receives no compatible BLE Battery Service (180F/2A19).", locale: locale)
        case .compatibleServiceFound:
            L10n.text("Compatible Battery Service 180F found. Reading requires an explicit connection.", locale: locale)
        case .reading:
            L10n.text("Reading Battery Level 2A19…", locale: locale)
        case let .percentage(value):
            L10n.format("%d %% · source: Battery Service 180F / Battery Level 2A19", value, locale: locale)
        case let .failed(message):
            L10n.format("Battery reading failed: %@", message, locale: locale)
        case .cancelled:
            L10n.text("Battery reading cancelled", locale: locale)
        }
    }
}

struct BluetoothCapabilityEvidence: Equatable, Sendable {
    let deviceName: String?
    let serviceUUIDs: [String]
    let classification: BluetoothEvidenceClassification
    let explanation: String
    let provesCameraControl: Bool

    static func discovered(name: String?, serviceUUIDs: [String]) -> Self {
        Self(
            deviceName: name,
            serviceUUIDs: Array(Set(serviceUUIDs.map(BluetoothBatteryPolicy.normalizedUUID))).sorted(),
            classification: .appAccessibleServiceAdvertisement,
            explanation: L10n.text("Core Bluetooth discovery shows app-accessible advertised services only; control support still requires a verified protocol."),
            provesCameraControl: false
        )
    }

    static func classicAudioProfile(_ profile: ClassicBluetoothProfile) -> Self {
        Self(
            deviceName: nil,
            serviceUUIDs: [],
            classification: .classicAudioProfileKnowledge,
            explanation: L10n.format("Known Classic Bluetooth profile %@ supports audio or media controls and does not prove camera control.", profile.rawValue),
            provesCameraControl: false
        )
    }
}
