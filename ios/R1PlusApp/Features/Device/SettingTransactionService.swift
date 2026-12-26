import CryptoKit
import Foundation

struct SettingConfirmation: Equatable, Sendable, CustomStringConvertible {
    let parameterID: UInt32
    let title: String
    let oldValue: String
    let newValue: String
    fileprivate let oldValueBytes: Data
    fileprivate let newValueBytes: Data
    fileprivate let token: String

    var description: String {
        "SettingConfirmation(parameterID: \(parameterID), title: \(title), oldValue: \(oldValue), newValue: \(newValue))"
    }
}

struct SettingTransactionResult: Equatable, Sendable {
    let parameterID: UInt32
    let verifiedValue: String
}

enum SettingTransactionError: Error, Equatable, LocalizedError {
    case notWritable
    case invalidValue
    case valueNotAllowed
    case confirmationMismatch
    case verificationFailedRollbackSucceeded
    case verificationFailedRollbackFailed

    var errorDescription: String? {
        switch self {
        case .notWritable: L10n.text("Setting is not writable")
        case .invalidValue: L10n.text("Invalid setting value")
        case .valueNotAllowed: L10n.text("Value is not allowed by Menu.xml")
        case .confirmationMismatch: L10n.text("The setting changed after confirmation. Refresh and try again.")
        case .verificationFailedRollbackSucceeded: L10n.text("Setting verification failed; rollback succeeded")
        case .verificationFailedRollbackFailed: L10n.text("Setting verification failed; rollback could not be verified")
        }
    }
}

actor SettingTransactionService {
    private let client: any DeviceClient
    private let tokenKey: SymmetricKey

    init(client: any DeviceClient, tokenKey: Data = Data(UUID().uuidString.utf8)) {
        self.client = client
        self.tokenKey = SymmetricKey(data: tokenKey)
    }

    func prepare(id: UInt32, newValue: String, menu: [DeviceSetting]) async throws -> SettingConfirmation {
        let (setting, newValueBytes) = try validate(id: id, value: newValue, menu: menu)
        try Task.checkCancellation()
        let oldValue = setting.normalizedWireValue(try await read(id))
        return SettingConfirmation(
            parameterID: id,
            title: setting.name,
            oldValue: setting.displayValue(for: oldValue),
            newValue: newValue,
            oldValueBytes: oldValue,
            newValueBytes: newValueBytes,
            token: token(id: id, oldValue: oldValue, newValue: newValueBytes)
        )
    }

    func apply(id: UInt32, newValue: String, confirmation: SettingConfirmation, menu: [DeviceSetting]) async throws -> SettingTransactionResult {
        let (setting, newValueBytes) = try validate(id: id, value: newValue, menu: menu)
        try Task.checkCancellation()
        let currentBeforeWrite = setting.normalizedWireValue(try await read(id))
        guard confirmation.parameterID == id,
              confirmation.oldValueBytes == currentBeforeWrite,
              confirmation.newValueBytes == newValueBytes,
              confirmation.token == token(id: id, oldValue: currentBeforeWrite, newValue: newValueBytes) else {
            throw SettingTransactionError.confirmationMismatch
        }
        try Task.checkCancellation()

        var cancellationAfterPossibleWrite = false
        do {
            try await write(id, value: newValueBytes)
        } catch is CancellationError {
            cancellationAfterPossibleWrite = true
        } catch {
            // A failed acknowledgement is ambiguous: the device may have applied the write.
        }
        cancellationAfterPossibleWrite = cancellationAfterPossibleWrite || Task.isCancelled

        let reconciliation = try await Task.detached { [self] in
            try await reconcile(id: id, desiredValue: newValueBytes, originalValue: confirmation.oldValueBytes, setting: setting)
        }.value
        switch reconciliation {
        case let .verified(value):
            return result(id: id, value: value, setting: setting)
        case .rolledBack:
            if cancellationAfterPossibleWrite { throw CancellationError() }
            throw SettingTransactionError.verificationFailedRollbackSucceeded
        }
    }

    private enum Reconciliation: Sendable {
        case verified(Data)
        case rolledBack
    }

    private func reconcile(id: UInt32, desiredValue: Data, originalValue: Data, setting: DeviceSetting) async throws -> Reconciliation {
        if let current = try? await read(id), setting.normalizedWireValue(current) == desiredValue {
            return .verified(desiredValue)
        }
        do {
            try await write(id, value: originalValue)
            guard setting.normalizedWireValue(try await read(id)) == originalValue else {
                throw SettingTransactionError.verificationFailedRollbackFailed
            }
            return .rolledBack
        } catch let error as SettingTransactionError {
            throw error
        } catch {
            throw SettingTransactionError.verificationFailedRollbackFailed
        }
    }

    private func validate(id: UInt32, value: String, menu: [DeviceSetting]) throws -> (DeviceSetting, Data) {
        guard SettingPolicy.cameraWritableIDs.contains(id), let setting = menu.first(where: { $0.id == id }) else {
            throw SettingTransactionError.notWritable
        }
        guard !value.isEmpty, !value.contains("\0"), value.utf8.count <= 255 else {
            throw SettingTransactionError.invalidValue
        }
        guard !setting.options.isEmpty, let wireValue = setting.wireValue(for: value) else {
            throw SettingTransactionError.valueNotAllowed
        }
        return (setting, wireValue)
    }

    private func read(_ id: UInt32) async throws -> Data {
        var payload = Data(); payload.appendUInt32LE(id)
        return try await client.request(group: 4, command: 0, payload: payload)
    }

    private func write(_ id: UInt32, value: Data) async throws {
        var payload = Data(); payload.appendUInt32LE(id); payload.append(UInt8(value.count)); payload.append(value)
        _ = try await client.request(group: 4, command: 1, payload: payload)
    }

    private func token(id: UInt32, oldValue: Data, newValue: Data) -> String {
        var message = Data()
        message.appendUInt32LE(id)
        message.appendUInt32LE(UInt32(oldValue.count))
        message.append(oldValue)
        message.appendUInt32LE(UInt32(newValue.count))
        message.append(newValue)
        return Data(HMAC<SHA256>.authenticationCode(for: message, using: tokenKey)).map { String(format: "%02x", $0) }.joined()
    }

    private func result(id: UInt32, value: Data, setting: DeviceSetting) -> SettingTransactionResult {
        SettingTransactionResult(parameterID: id, verifiedValue: setting.displayValue(for: value))
    }
}
