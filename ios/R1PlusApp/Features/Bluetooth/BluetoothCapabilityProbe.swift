@preconcurrency import CoreBluetooth
import Foundation

@MainActor
final class BluetoothCapabilityProbe: NSObject, ObservableObject {
    enum State: Equatable {
        case idle
        case waitingForBluetooth
        case scanning
        case compatibleServiceFound(BluetoothDiscoveryCandidate)
        case readingBattery(BluetoothDiscoveryCandidate)
        case batteryPercentage(Int)
        case finished
        case failed(message: String)
        case cancelled
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var evidence: [BluetoothCapabilityEvidence] = []

    private var central: CBCentralManager?
    private var timeoutTask: Task<Void, Never>?
    private var candidateExpiryTask: Task<Void, Never>?
    private var policy: BluetoothProbePolicy?
    private var compatiblePeripheral: CBPeripheral?
    private var compatibleCandidate: BluetoothDiscoveryCandidate?
    private var candidateDiscoveredAt: Date?
    private var candidateLease: BluetoothCandidateLease?

    func start(policy: BluetoothProbePolicy) {
        stopAndDisconnect()
        evidence = []
        clearCompatibleCandidate()
        guard policy.validation == .allowed else {
            state = .failed(message: policy.validation == .rejectedUserStartRequired
                ? L10n.text("Start Bluetooth discovery from the app when you are ready.")
                : L10n.text("Bluetooth discovery needs a positive timeout."))
            return
        }
        self.policy = policy
        state = .waitingForBluetooth
        central = CBCentralManager(delegate: self, queue: nil)
    }

    func readBattery(for candidate: BluetoothDiscoveryCandidate) {
        guard state == .compatibleServiceFound(candidate),
              candidate == compatibleCandidate,
              let discoveredAt = candidateDiscoveredAt,
              BluetoothBatteryPolicy.isCandidateCurrent(discoveredAt: discoveredAt),
              let peripheral = compatiblePeripheral,
              let central else {
            clearCompatibleCandidate()
            state = .failed(message: L10n.text("Select the compatible peripheral found by this probe before reading its battery."))
            return
        }
        candidateExpiryTask?.cancel()
        candidateExpiryTask = nil
        stopScan()
        state = .readingBattery(candidate)
        peripheral.delegate = self
        central.connect(peripheral, options: nil)
    }

    func cancel() {
        stopAndDisconnect()
        policy = nil
        state = .cancelled
    }

    private func stopAndDisconnect() {
        stopScan()
        candidateExpiryTask?.cancel()
        candidateExpiryTask = nil
        if let peripheral = compatiblePeripheral { central?.cancelPeripheralConnection(peripheral) }
        clearCompatibleCandidate()
    }

    private func clearCompatibleCandidate() {
        candidateLease = nil
        compatiblePeripheral = nil
        compatibleCandidate = nil
        candidateDiscoveredAt = nil
    }
}

extension BluetoothCapabilityProbe: @MainActor CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            guard let policy, policy.validation == .allowed else { return }
            state = .scanning
            central.scanForPeripherals(
                withServices: [CBUUID(string: BluetoothBatteryPolicy.batteryServiceUUID)],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
            timeoutTask = Task { [weak self] in
                do { try await Task.sleep(for: policy.timeout) }
                catch { return }
                guard let self else { return }
                self.stopScan()
                if case .scanning = self.state { self.state = .finished }
            }
        case .unauthorized:
            stopScan()
            state = .failed(message: L10n.text("Bluetooth access is off. Enable it in Settings to run discovery."))
        case .unsupported:
            stopScan()
            state = .failed(message: L10n.text("This iPhone cannot run Core Bluetooth discovery."))
        case .poweredOff:
            stopScan()
            state = .failed(message: L10n.text("Turn on Bluetooth, then start discovery again."))
        case .resetting, .unknown:
            state = .waitingForBluetooth
        @unknown default:
            stopScan()
            state = .failed(message: L10n.text("Bluetooth discovery is unavailable."))
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let advertised = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let overflow = advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? []
        let serviceUUIDs = (advertised + overflow).map(\.uuidString)
        let name = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let item = BluetoothCapabilityEvidence.discovered(name: name, serviceUUIDs: serviceUUIDs)
        if !evidence.contains(item) { evidence.append(item) }

        let candidate = BluetoothDiscoveryCandidate(token: peripheral.identifier, displayName: name, advertisedServiceUUIDs: serviceUUIDs)
        guard candidate.offersStandardBatteryService else { return }
        compatiblePeripheral = peripheral
        compatibleCandidate = candidate
        candidateDiscoveredAt = Date()
        candidateLease = BluetoothCandidateLease(candidate: candidate)
        let expiryLease = candidateLease
        stopScan()
        state = .compatibleServiceFound(candidate)
        candidateExpiryTask?.cancel()
        candidateExpiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(BluetoothBatteryPolicy.candidateLifetime)) }
            catch { return }
            guard !Task.isCancelled,
                  let self,
                  self.candidateLease == expiryLease,
                  self.compatibleCandidate == candidate else { return }
            self.clearCompatibleCandidate()
            if self.state == .compatibleServiceFound(candidate) { self.state = .finished }
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral == compatiblePeripheral else {
            central.cancelPeripheralConnection(peripheral)
            return
        }
        peripheral.discoverServices([CBUUID(string: BluetoothBatteryPolicy.batteryServiceUUID)])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard peripheral == compatiblePeripheral else { return }
        state = .failed(message: L10n.text("The compatible BLE peripheral could not be connected."))
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard peripheral == compatiblePeripheral else { return }
        if error != nil, case .readingBattery = state {
            state = .failed(message: L10n.text("The BLE connection ended before Battery Level 2A19 was read."))
        }
    }

    private func stopScan() {
        timeoutTask?.cancel()
        timeoutTask = nil
        central?.stopScan()
    }

    private func finishBatteryRead(_ result: State) {
        state = result
        if let peripheral = compatiblePeripheral { central?.cancelPeripheralConnection(peripheral) }
        clearCompatibleCandidate()
    }
}

extension BluetoothCapabilityProbe: @MainActor CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral == compatiblePeripheral, error == nil,
              let service = peripheral.services?.first(where: { BluetoothBatteryPolicy.normalizedUUID($0.uuid.uuidString) == BluetoothBatteryPolicy.batteryServiceUUID }) else {
            finishBatteryRead(.failed(message: L10n.text("Battery Service 180F was not found after connecting.")))
            return
        }
        peripheral.discoverCharacteristics([CBUUID(string: BluetoothBatteryPolicy.batteryLevelCharacteristicUUID)], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral == compatiblePeripheral, error == nil,
              let characteristic = service.characteristics?.first(where: { BluetoothBatteryPolicy.normalizedUUID($0.uuid.uuidString) == BluetoothBatteryPolicy.batteryLevelCharacteristicUUID }) else {
            finishBatteryRead(.failed(message: L10n.text("Battery Level characteristic 2A19 was not found.")))
            return
        }
        peripheral.readValue(for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral == compatiblePeripheral,
              BluetoothBatteryPolicy.normalizedUUID(characteristic.uuid.uuidString) == BluetoothBatteryPolicy.batteryLevelCharacteristicUUID,
              error == nil,
              let value = characteristic.value,
              let percentage = BluetoothBatteryPolicy.parseBatteryLevel(value) else {
            finishBatteryRead(.failed(message: L10n.text("Battery Level 2A19 did not contain one value from 0 through 100.")))
            return
        }
        finishBatteryRead(.batteryPercentage(percentage))
    }
}
