import Foundation

@MainActor
final class RideConsoleViewModel: ObservableObject {
    @Published private(set) var state: RideConsoleState
    private let startLocalCapture: @MainActor () -> Void
    private let prepareCamera: @MainActor () -> Void

    init(
        state: RideConsoleState = .initial,
        startLocalCapture: @escaping @MainActor () -> Void = {},
        prepareCamera: @escaping @MainActor () -> Void = {}
    ) {
        self.state = state
        self.startLocalCapture = startLocalCapture
        self.prepareCamera = prepareCamera
    }

    func captureLocally() { guard state.camera.canCaptureLocally else { return }; startLocalCapture() }
    func reviewPreparation() { prepareCamera() }
    func update(_ state: RideConsoleState) { self.state = state }
}
