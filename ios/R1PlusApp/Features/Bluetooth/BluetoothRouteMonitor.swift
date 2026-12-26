import AVFAudio
import Foundation

/// Observes the public audio route to know when the paired Bluetooth
/// intercom is connected for HFP/A2DP without using private Bluetooth APIs.
@MainActor
final class BluetoothRouteMonitor: ObservableObject {
    static let shared = BluetoothRouteMonitor()
    @Published private(set) var isBluetoothConnected = false

    private var observer: NSObjectProtocol?

    init() {
        refresh()
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        observer = observer ?? NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func refresh() {
        let session = AVAudioSession.sharedInstance()
        let bluetoothTypes: Set<AVAudioSession.Port> = [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE]
        let outputs = session.currentRoute.outputs.contains { bluetoothTypes.contains($0.portType) }
        let inputs = session.currentRoute.inputs.contains { bluetoothTypes.contains($0.portType) }
        let availableInputs = (session.availableInputs ?? []).contains { $0.portType == .bluetoothHFP }
        isBluetoothConnected = outputs || inputs || availableInputs
    }
}
