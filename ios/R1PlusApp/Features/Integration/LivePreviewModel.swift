import Foundation

protocol LivePreviewSession: Sendable {
    func start() async throws
    func nextFrame() async throws -> MJPEGFrame
    func stop() async
}

actor RTSPMJPEGLivePreviewSession: LivePreviewSession {
    private let client: RTSPMJPEGClient
    private var assembler = RTPJPEGFrameAssembler()

    init(client: RTSPMJPEGClient = RTSPMJPEGClient(
        control: NetworkRTSPControlTransport(),
        datagrams: NetworkRTPDatagramTransport()
    )) {
        self.client = client
    }

    func start() async throws {
        assembler.reset()
        try await client.start()
    }

    func nextFrame() async throws -> MJPEGFrame {
        var workingAssembler = assembler
        let frame = try await client.nextFrame(assembler: &workingAssembler) { ProcessInfo.processInfo.systemUptime }
        assembler = workingAssembler
        return frame
    }

    func stop() async {
        await client.cancel()
        assembler.reset()
    }
}

actor RTSPMJPEGPlaybackStreamSession {
    private let client: RTSPMJPEGClient
    private var assembler = RTPJPEGFrameAssembler()

    init(
        debugLog: (@Sendable (String) -> Void)? = nil,
        client: RTSPMJPEGClient? = nil
    ) {
        self.client = client ?? RTSPMJPEGClient(
            control: NetworkRTSPControlTransport(),
            datagrams: NetworkRTPDatagramTransport(),
            debugLog: debugLog
        )
    }

    func start() async throws {
        assembler.reset()
        try await client.start()
    }

    func nextFrame() async throws -> MJPEGFrame {
        var workingAssembler = assembler
        let frame = try await client.nextFrame(assembler: &workingAssembler, now: { ProcessInfo.processInfo.systemUptime }, exitOnDeadline: true)
        assembler = workingAssembler
        return frame
    }

    func stop() async {
        await client.cancel()
        assembler.reset()
    }
}

enum LivePreviewState: Equatable, Sendable {
    case idle
    case starting
    case live(jpegData: Data, width: Int, height: Int)
    case unavailable(String)
    case stopped
}

struct LivePreviewCapability: Equatable, Sendable {
    static let productionUnavailableReason = L10n.text("Live preview is unavailable because RFC 2435 JPEG reconstruction is not yet validated for this device.")

    let permitsPreview: Bool
    let unavailableReason: String

    static let production = LivePreviewCapability(permitsPreview: true, unavailableReason: "")
    static let unavailable = LivePreviewCapability(permitsPreview: false, unavailableReason: productionUnavailableReason)
}

@MainActor
final class LivePreviewModel: ObservableObject {
    @Published private(set) var state: LivePreviewState = .idle
    let capability: LivePreviewCapability
    private let session: (any LivePreviewSession)?
    private var task: Task<Void, Never>?
    private var shutdownTask: Task<Void, Never>?
    private var generation = 0

    init(
        capability: LivePreviewCapability = .production,
        session: (any LivePreviewSession)? = RTSPMJPEGLivePreviewSession()
    ) {
        self.capability = capability
        self.session = session
    }

    func start() {
        guard capability.permitsPreview, let session else {
            state = .unavailable(capability.unavailableReason)
            return
        }

        generation += 1
        let ownedGeneration = generation
        let previousTask = task
        previousTask?.cancel()
        task = nil
        let precedingShutdown = previousTask.map { enqueueTermination(of: $0, session: session) } ?? shutdownTask
        state = .starting

        let nextTask = Task { [weak self] in
            if let precedingShutdown { await precedingShutdown.value }
            guard let self, self.generation == ownedGeneration, !Task.isCancelled else { return }
            do {
                try await session.start()
                while !Task.isCancelled {
                    let frame = try await session.nextFrame()
                    guard self.generation == ownedGeneration, !Task.isCancelled else { return }
                    self.state = .live(jpegData: frame.jpegData, width: frame.width, height: frame.height)
                }
            } catch is CancellationError {
                return
            } catch {
                guard self.generation == ownedGeneration, !Task.isCancelled else { return }
                self.state = .unavailable(error.localizedDescription)
            }
        }
        task = nextTask
        Task { [weak self] in
            await nextTask.value
            guard let self, self.generation == ownedGeneration else { return }
            let cleanup = self.enqueueStop(of: session)
            await cleanup.value
            if self.generation == ownedGeneration { self.task = nil }
        }
    }

    func stop() {
        _ = beginEndingCurrentSession(with: .stopped)
    }

    func stopAndWait() async {
        if let shutdown = beginEndingCurrentSession(with: .stopped) { await shutdown.value }
    }

    func cancel() {
        _ = beginEndingCurrentSession(with: .idle)
    }

    func cancelAndWait() async {
        if let shutdown = beginEndingCurrentSession(with: .idle) { await shutdown.value }
    }

    private func beginEndingCurrentSession(with finalState: LivePreviewState) -> Task<Void, Never>? {
        generation += 1
        state = finalState
        guard let session else { return shutdownTask }
        if let ownedTask = task {
            ownedTask.cancel()
            task = nil
            return enqueueTermination(of: ownedTask, session: session)
        }
        return shutdownTask
    }

    private func enqueueTermination(
        of ownedTask: Task<Void, Never>,
        session: any LivePreviewSession
    ) -> Task<Void, Never> {
        let precedingShutdown = shutdownTask
        let next = Task {
            if let precedingShutdown { await precedingShutdown.value }
            await session.stop()
            await ownedTask.value
        }
        shutdownTask = next
        return next
    }

    private func enqueueStop(of session: any LivePreviewSession) -> Task<Void, Never> {
        let precedingShutdown = shutdownTask
        let next = Task {
            if let precedingShutdown { await precedingShutdown.value }
            await session.stop()
        }
        shutdownTask = next
        return next
    }
}
