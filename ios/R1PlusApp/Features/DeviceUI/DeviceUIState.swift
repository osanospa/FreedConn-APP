import Foundation

enum DeviceUIConnection: Equatable, Sendable {
    case connected, connecting, offline, failed

    var accessibilityValue: String {
        switch self {
        case .connected: L10n.text("Connected to R1-Plus")
        case .connecting: L10n.text("Connecting to R1-Plus")
        case .offline: L10n.text("R1-Plus is offline")
        case .failed: L10n.text("R1-Plus connection is unavailable")
        }
    }
}

enum DeviceSettingsPhase: Equatable, Sendable {
    case idle
    case loading
    case loaded
    case failed(String)
}

// MARK: - Safe settings and pending selections

enum PendingSettingOutcome: String, Codable, Equatable, Sendable {
    case queued
    case applied
    case unchanged
    case stale
    case failed
    case cancelled

    var displayText: String {
        switch self {
        case .queued: L10n.text("Queued")
        case .applied: L10n.text("Applied and verified")
        case .unchanged: L10n.text("Already current")
        case .stale: L10n.text("No longer available")
        case .failed: L10n.text("Could not be applied")
        case .cancelled: L10n.text("Cancelled safely")
        }
    }
}

struct SafeDeviceSetting: Identifiable, Equatable, Sendable {
    let parameterID: UInt32
    let title: String
    let value: String
    let options: [String]
    let pendingValue: String?
    let pendingOutcome: PendingSettingOutcome?
    let readFailed: Bool

    init(
        parameterID: UInt32,
        title: String,
        value: String,
        options: [String],
        pendingValue: String? = nil,
        pendingOutcome: PendingSettingOutcome? = nil,
        readFailed: Bool = false
    ) {
        self.parameterID = parameterID
        self.title = title
        self.value = value
        self.options = options
        self.pendingValue = pendingValue
        self.pendingOutcome = pendingOutcome
        self.readFailed = readFailed
    }

    init(id: String, title: String, value: String, detail: String, isEditable: Bool) {
        self.parameterID = UInt32(id) ?? 0
        self.title = title
        self.value = value
        self.options = []
        self.pendingValue = nil
        self.pendingOutcome = nil
        self.readFailed = false
    }

    var id: String { String(parameterID) }
    var isEditable: Bool { !options.isEmpty }
    var detail: String {
        isEditable ? L10n.text("Choose one option verified by Menu.xml") : L10n.text("Current value from R1-Plus · Read only")
    }
}

struct PendingSettingIntent: Codable, Equatable, Sendable {
    let parameterID: UInt32
    let value: String
}

struct PendingSettingCatalogEntry: Codable, Equatable, Sendable {
    let parameterID: UInt32
    let title: String
    let currentValue: String
    let options: [String]
}

struct PendingSettingDocument: Codable, Equatable, Sendable {
    var pending: [PendingSettingIntent]
    var catalog: [PendingSettingCatalogEntry]

    static let empty = PendingSettingDocument(pending: [], catalog: [])

    func offlineSettings(outcomes: [UInt32: PendingSettingOutcome] = [:]) -> [SafeDeviceSetting] {
        let pendingByID = Dictionary(uniqueKeysWithValues: pending.map { ($0.parameterID, $0.value) })
        return catalog.map { entry in
            SafeDeviceSetting(
                parameterID: entry.parameterID,
                title: entry.title,
                value: entry.currentValue,
                options: entry.options,
                pendingValue: pendingByID[entry.parameterID],
                pendingOutcome: outcomes[entry.parameterID] ?? (pendingByID[entry.parameterID] == nil ? nil : .queued)
            )
        }
    }
}

enum PendingSettingStoreError: Error, Equatable {
    case settingUnavailable
    case optionUnavailable
}

/// Stores only non-secret, fixed-allowlist setting metadata and explicit pending selections.
/// The file lives under Application Support and every mutation uses Foundation's atomic write.
actor PendingSettingStore {
    private let fileURL: URL
    private let fileManager: FileManager
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(fileURL: URL = PendingSettingStore.applicationSupportFileURL(), fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager
        encoder.outputFormatting = [.sortedKeys]
    }

    func load() throws -> PendingSettingDocument {
        guard fileManager.fileExists(atPath: fileURL.path) else { return .empty }
        return try decoder.decode(PendingSettingDocument.self, from: Data(contentsOf: fileURL))
    }

    func replaceValidatedCatalog(with settings: [SafeDeviceSetting]) throws {
        var document = try load()
        document.catalog = Self.validatedCatalog(from: settings)
        try persist(document)
    }

    func select(id: UInt32, value: String) throws {
        var document = try load()
        guard let setting = document.catalog.first(where: { $0.parameterID == id }) else {
            throw PendingSettingStoreError.settingUnavailable
        }
        guard Self.isValidOption(value), setting.options.contains(value) else {
            throw PendingSettingStoreError.optionUnavailable
        }
        document.pending.removeAll { $0.parameterID == id }
        if value != setting.currentValue {
            document.pending.append(PendingSettingIntent(parameterID: id, value: value))
            document.pending.sort { $0.parameterID < $1.parameterID }
        }
        try persist(document)
    }

    func remove(id: UInt32) throws {
        var document = try load()
        document.pending.removeAll { $0.parameterID == id }
        try persist(document)
    }

    private func persist(_ document: PendingSettingDocument) throws {
        try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(document).write(to: fileURL, options: .atomic)
    }

    private static func validatedCatalog(from settings: [SafeDeviceSetting]) -> [PendingSettingCatalogEntry] {
        var byID: [UInt32: SafeDeviceSetting] = [:]
        for setting in settings where byID[setting.parameterID] == nil {
            byID[setting.parameterID] = setting
        }
        return SettingPolicy.cameraDescriptors.compactMap { descriptor in
            guard SettingPolicy.cameraWritableIDs.contains(descriptor.id),
                  let setting = byID[descriptor.id] else { return nil }
            var seen: Set<String> = []
            let options = setting.options.filter { isValidOption($0) && seen.insert($0).inserted }
            guard !options.isEmpty else { return nil }
            return PendingSettingCatalogEntry(
                parameterID: descriptor.id,
                title: descriptor.title,
                currentValue: setting.value,
                options: options
            )
        }
    }

    private static func isValidOption(_ value: String) -> Bool {
        !value.isEmpty && !value.contains("\0") && value.utf8.count <= 255
    }

    private static func applicationSupportFileURL(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base
            .appendingPathComponent("R1PlusApp", isDirectory: true)
            .appendingPathComponent("PendingSettings", isDirectory: true)
            .appendingPathComponent("pending-settings.json")
    }
}

// MARK: - Legacy confirmation presentation

struct SettingConfirmationPresentation: Equatable, Sendable {
    let parameterID: UInt32
    let title: String
    let oldValue: String
    let newValue: String
}

enum BluetoothProbeUIState: Equatable, Sendable {
    case notStarted
    case waiting
    case scanning
    case finished
    case cancelled
    case failed(message: String)

    var accessibilityValue: String {
        switch self {
        case .notStarted: L10n.text("Not started")
        case .waiting: L10n.text("Waiting for Bluetooth")
        case .scanning: L10n.text("Scanning for app-accessible Bluetooth services")
        case .finished: L10n.text("Probe completed")
        case .cancelled: L10n.text("Probe cancelled")
        case let .failed(message): L10n.format("Probe failed: %@", message)
        }
    }
}

struct BluetoothEvidence: Equatable, Sendable {
    let verifiedProfiles: [String]
    let cameraControlConfirmed: Bool
    let explanation: String
    let probeState: BluetoothProbeUIState
    let discoveredServices: [String]
    let batteryState: BluetoothBatteryState
    let compatibleCandidate: BluetoothDiscoveryCandidate?

    static let initial = BluetoothEvidence(
        verifiedProfiles: ClassicBluetoothProfile.allCases.map(\.rawValue),
        cameraControlConfirmed: false,
        explanation: L10n.text("Known Classic audio profiles are separate from the app-accessible capability probe. Bluetooth camera control is not confirmed."),
        probeState: .notStarted,
        discoveredServices: [],
        batteryState: .notAvailable,
        compatibleCandidate: nil
    )
}

struct DeviceDiagnostic: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let result: String
    init(id: UUID = UUID(), name: String, result: String) { self.id = id; self.name = name; self.result = result }
    var accessibilityValue: String { "\(name): \(result)" }
}

struct DeviceSettingGroup: Identifiable, Equatable, Sendable {
    let category: SettingCategory
    let settings: [SafeDeviceSetting]
    var id: SettingCategory { category }
}

struct DeviceUIState: Equatable, Sendable {
    static let diagnosticLimit = 8
    let connection: DeviceUIConnection
    let settingsPhase: DeviceSettingsPhase
    let settings: [SafeDeviceSetting]
    let pendingConfirmation: SettingConfirmationPresentation?
    let transactionMessage: String?
    let bluetooth: BluetoothEvidence
    let diagnostics: [DeviceDiagnostic]

    var settingGroups: [DeviceSettingGroup] {
        SettingCategory.allCases.compactMap { category in
            let categorySettings = SettingPolicy.cameraDescriptors
                .filter { $0.category == category }
                .compactMap { descriptor in settings.first { $0.parameterID == descriptor.id } }
            return categorySettings.isEmpty ? nil : DeviceSettingGroup(category: category, settings: categorySettings)
        }
    }

    init(
        connection: DeviceUIConnection,
        settingsPhase: DeviceSettingsPhase,
        settings: [SafeDeviceSetting],
        pendingConfirmation: SettingConfirmationPresentation?,
        transactionMessage: String?,
        bluetooth: BluetoothEvidence,
        diagnostics: [DeviceDiagnostic]
    ) {
        self.connection = connection
        self.settingsPhase = settingsPhase
        self.settings = settings
        self.pendingConfirmation = pendingConfirmation
        self.transactionMessage = transactionMessage
        self.bluetooth = bluetooth
        self.diagnostics = Array(diagnostics.prefix(Self.diagnosticLimit))
    }

    static let initial = DeviceUIState(
        connection: .offline,
        settingsPhase: .idle,
        settings: [],
        pendingConfirmation: nil,
        transactionMessage: nil,
        bluetooth: .initial,
        diagnostics: []
    )
}
