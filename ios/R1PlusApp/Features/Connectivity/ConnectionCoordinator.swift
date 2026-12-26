import Foundation

protocol LocalNetworkProbing: Sendable {
    func probe() async throws
}

struct ConnectionRetryPolicy: Sendable {
    let maxProbeAttempts: Int
    let delays: [Duration]

    static let resilient = ConnectionRetryPolicy(
        maxProbeAttempts: 3,
        delays: [.milliseconds(300), .seconds(1)]
    )
}

enum ConnectionCoordinatorState: Equatable, Sendable {
    case idle
    case joiningWiFi
    case probing(attempt: Int)
    case retrying(nextAttempt: Int)
    case waitingForForeground(nextAttempt: Int)
    case ready
    case failed(message: String)
    case cancelled
}

@MainActor
final class ConnectionCoordinator: ObservableObject {
    typealias Sleep = @Sendable (Duration) async throws -> Void

    @Published private(set) var state: ConnectionCoordinatorState = .idle
    private(set) var pendingNetwork: WiFiNetworkCredentials?

    private let joiner: any WiFiJoining
    private let probe: any LocalNetworkProbing
    private let retryPolicy: ConnectionRetryPolicy
    private let sleep: Sleep
    private let stateChanged: (ConnectionCoordinatorState) -> Void
    private var operation: Task<Void, Never>?
    private var operationGeneration = 0
    private var nextForegroundAttempt: Int?

    init(
        joiner: any WiFiJoining,
        probe: any LocalNetworkProbing,
        retryPolicy: ConnectionRetryPolicy = .resilient,
        sleep: @escaping Sleep = { try await Task.sleep(for: $0) },
        stateChanged: @escaping (ConnectionCoordinatorState) -> Void = { _ in }
    ) {
        self.joiner = joiner
        self.probe = probe
        self.retryPolicy = retryPolicy
        self.sleep = sleep
        self.stateChanged = stateChanged
    }

    func prepare(using credentials: WiFiNetworkCredentials) async {
        let previous = operation
        previous?.cancel()
        operationGeneration += 1
        let generation = operationGeneration
        pendingNetwork = credentials
        nextForegroundAttempt = nil
        if let previous { await previous.value }
        guard operationGeneration == generation else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runInitialConnection(credentials: credentials)
        }
        operation = task
        await task.value
        if operationGeneration == generation { operation = nil }
    }

    func verifyCurrentNetwork() async {
        await verifyCurrentNetwork(maxAttempts: retryPolicy.maxProbeAttempts, delays: retryPolicy.delays)
    }

    func verifyCurrentNetworkOnce() async {
        await verifyCurrentNetwork(maxAttempts: 1, delays: [])
    }

    private func verifyCurrentNetwork(maxAttempts: Int, delays: [Duration]) async {
        let previous = operation
        previous?.cancel()
        operationGeneration += 1
        let generation = operationGeneration
        pendingNetwork = nil
        nextForegroundAttempt = nil
        if let previous { await previous.value }
        guard operationGeneration == generation else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runProbe(startingAt: 1, maximumAttempts: maxAttempts, delays: delays)
        }
        operation = task
        await task.value
        if operationGeneration == generation { operation = nil }
    }

    func cancelCurrentOperation() {
        operationGeneration += 1
        operation?.cancel()
        nextForegroundAttempt = nil
        pendingNetwork = nil
        transition(to: .cancelled)
    }

    func cancel() async {
        cancelCurrentOperation()
        await joiner.cancel()
    }

    func markWaitingForForeground(nextAttempt: Int) {
        guard nextAttempt > 0 else { return }
        nextForegroundAttempt = nextAttempt
        transition(to: .waitingForForeground(nextAttempt: nextAttempt))
    }

    func continueInForeground() async {
        guard let attempt = nextForegroundAttempt else { return }
        nextForegroundAttempt = nil
        operationGeneration += 1
        let generation = operationGeneration
        let previous = operation
        previous?.cancel()
        if let previous { await previous.value }
        guard operationGeneration == generation else { return }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runProbe(startingAt: attempt)
        }
        operation = task
        await task.value
        if operationGeneration == generation { operation = nil }
    }

    private func runInitialConnection(credentials: WiFiNetworkCredentials) async {
        transition(to: .joiningWiFi)
        do {
            try await joiner.join(credentials)
            guard !Task.isCancelled else { return }
            await runProbe(startingAt: 1)
        } catch is CancellationError {
            if state != .cancelled { transition(to: .cancelled) }
            pendingNetwork = nil
        } catch let error as WiFiJoinError {
            if error == .cancelled { transition(to: .cancelled) }
            else { transition(to: .failed(message: error.localizedDescription)) }
            pendingNetwork = nil
        } catch {
            transition(to: .failed(message: L10n.text("The camera Wi-Fi network could not be joined.")))
            pendingNetwork = nil
        }
    }

    private func runProbe(
        startingAt firstAttempt: Int,
        maximumAttempts: Int? = nil,
        delays: [Duration]? = nil
    ) async {
        let maximumAttempts = maximumAttempts ?? retryPolicy.maxProbeAttempts
        let delays = delays ?? retryPolicy.delays
        guard maximumAttempts > 0, firstAttempt <= maximumAttempts else {
            transition(to: .failed(message: L10n.text("R1-Plus is not reachable on its local network.")))
            pendingNetwork = nil
            return
        }

        for attempt in firstAttempt...maximumAttempts {
            guard !Task.isCancelled else { return }
            transition(to: .probing(attempt: attempt))
            do {
                try await probe.probe()
                guard !Task.isCancelled else { return }
                pendingNetwork = nil
                transition(to: .ready)
                return
            } catch is CancellationError {
                if state != .cancelled { transition(to: .cancelled) }
                return
            } catch {
                guard attempt < maximumAttempts else {
                    pendingNetwork = nil
                    transition(to: .failed(message: L10n.text("R1-Plus is not reachable on its local network.")))
                    return
                }
                let nextAttempt = attempt + 1
                transition(to: .retrying(nextAttempt: nextAttempt))
                let delay = delays.isEmpty ? .zero : delays[min(attempt - 1, delays.count - 1)]
                do { try await sleep(delay) }
                catch { return }
            }
        }
    }

    private func transition(to newState: ConnectionCoordinatorState) {
        state = newState
        stateChanged(newState)
    }
}
