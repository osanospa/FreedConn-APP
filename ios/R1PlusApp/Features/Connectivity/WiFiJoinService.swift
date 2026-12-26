import Foundation
import NetworkExtension

struct WiFiNetworkCredentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let ssid: String
    let passphrase: String

    var description: String { "WiFiNetworkCredentials(ssid: [REDACTED], passphrase: [REDACTED])" }
    var debugDescription: String { description }
}

protocol WiFiJoining: Sendable {
    func join(_ credentials: WiFiNetworkCredentials) async throws
    func cancel() async
}

enum WiFiJoinError: LocalizedError, Equatable {
    case invalidNetworkName
    case invalidPassphrase
    case userDenied
    case appMustBeForeground
    case requestInProgress
    case cancelled
    case unavailable

    var errorDescription: String? {
        switch self {
        case .invalidNetworkName: L10n.text("The R1-Plus Wi-Fi network name is invalid.")
        case .invalidPassphrase: L10n.text("The R1-Plus Wi-Fi passphrase is invalid.")
        case .userDenied: L10n.text("Wi-Fi access was not allowed. Open the app and try again when you are ready.")
        case .appMustBeForeground: L10n.text("Open R1-Plus to join the camera Wi-Fi network.")
        case .requestInProgress: L10n.text("A Wi-Fi join request is already in progress.")
        case .cancelled: L10n.text("The Wi-Fi join was cancelled.")
        case .unavailable: L10n.text("The camera Wi-Fi network could not be joined.")
        }
    }
}

actor WiFiJoinService: WiFiJoining {
    private let manager: NEHotspotConfigurationManager
    private var activeSSID: String?
    private var cancelled = false

    init(manager: NEHotspotConfigurationManager = .shared) {
        self.manager = manager
    }

    func join(_ credentials: WiFiNetworkCredentials) async throws {
        guard !credentials.ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw WiFiJoinError.invalidNetworkName
        }
        guard credentials.passphrase.count >= 8 else { throw WiFiJoinError.invalidPassphrase }
        guard activeSSID == nil else { throw WiFiJoinError.requestInProgress }

        activeSSID = credentials.ssid
        cancelled = false
        defer { activeSSID = nil }

        let configuration = NEHotspotConfiguration(
            ssid: credentials.ssid,
            passphrase: credentials.passphrase,
            isWEP: false
        )
        configuration.joinOnce = true

        let manager = manager
        let ssid = credentials.ssid
        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    manager.apply(configuration) { error in
                        if let error {
                            if Self.isAlreadyAssociated(error) { continuation.resume(returning: ()) }
                            else { continuation.resume(throwing: Self.map(error)) }
                        } else {
                            continuation.resume(returning: ())
                        }
                    }
                }
            } onCancel: {
                manager.removeConfiguration(forSSID: ssid)
            }
        } catch is CancellationError {
            manager.removeConfiguration(forSSID: ssid)
            throw WiFiJoinError.cancelled
        }

        if cancelled || Task.isCancelled {
            manager.removeConfiguration(forSSID: ssid)
            throw WiFiJoinError.cancelled
        }
    }

    func cancel() {
        cancelled = true
        if let activeSSID { manager.removeConfiguration(forSSID: activeSSID) }
    }

    private nonisolated static func isAlreadyAssociated(_ error: Error) -> Bool {
        NEHotspotConfigurationError(rawValue: (error as NSError).code) == .alreadyAssociated
    }

    private nonisolated static func map(_ error: Error) -> WiFiJoinError {
        guard let code = NEHotspotConfigurationError(rawValue: (error as NSError).code) else { return .unavailable }
        switch code {
        case .invalidSSID: return .invalidNetworkName
        case .invalidWPAPassphrase, .invalidWEPPassphrase: return .invalidPassphrase
        case .userDenied: return .userDenied
        case .applicationIsNotInForeground: return .appMustBeForeground
        case .pending: return .requestInProgress
        case .alreadyAssociated: return .unavailable
        default: return .unavailable
        }
    }
}
