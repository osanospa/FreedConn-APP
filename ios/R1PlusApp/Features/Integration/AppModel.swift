import Combine
import Foundation
import SwiftUI
import UIKit

@MainActor
final class AppModelLifecycleCoordinator {
    private let coordinator: AppLifecycleCoordinator
    private let foregroundDidBecomeActive: @MainActor () -> Void
    private let backgroundDidBegin: @MainActor () -> Void

    init(
        coordinator: AppLifecycleCoordinator,
        foregroundDidBecomeActive: @escaping @MainActor () -> Void,
        backgroundDidBegin: @escaping @MainActor () -> Void
    ) {
        self.coordinator = coordinator
        self.foregroundDidBecomeActive = foregroundDidBecomeActive
        self.backgroundDidBegin = backgroundDidBegin
    }

    var isInBackground: Bool { coordinator.isInBackground }

    func scenePhaseChanged(_ phase: ScenePhase) async {
        if phase == .background { backgroundDidBegin() }
        await coordinator.scenePhaseChanged(phase)
        if phase == .active { foregroundDidBecomeActive() }
    }
}

enum ConnectionSetupPhase: Equatable, Sendable {
    case idle
    case connecting
    case retrying
    case verifiedSuccess
    case failed(String)
}

struct ConnectionSetupState: CustomStringConvertible, CustomDebugStringConvertible {
    static let defaultSSID = "Freedconn"

    var isPresented = false
    var ssid = defaultSSID
    var password = ""
    var revealsPassword = false
    var phase: ConnectionSetupPhase = .idle

    var description: String {
        "ConnectionSetupState(isPresented: \(isPresented), ssid: [REDACTED], password: [REDACTED], phase: \(phase))"
    }
    var debugDescription: String { description }
}

protocol SafeDeviceConfigurationReading: Sendable {
    func readSafeSettings() async throws -> SafeDeviceConfigurationSnapshot
}

struct SafeDeviceConfigurationSnapshot: Sendable {
    let menu: [DeviceSetting]
    let settings: [SafeDeviceSetting]
}

actor SafeDeviceConfigurationReader: SafeDeviceConfigurationReading {
    private let client: any DeviceClient
    init(client: any DeviceClient) { self.client = client }

    func readSafeSettings() async throws -> SafeDeviceConfigurationSnapshot {
        let parsed: [DeviceSetting]
        do {
            let client = self.client
            let menuData = try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask { try await client.requestMenu() }
                group.addTask {
                    try await Task.sleep(for: .seconds(2))
                    throw MenuParserError.invalidXML
                }
                guard let first = try await group.next() else { throw MenuParserError.invalidXML }
                group.cancelAll()
                return first
            }
            parsed = try MenuParser().parse(menuData)
        } catch {
            if let fallback = Self.bundledMenu() {
                parsed = fallback
            } else {
                throw error
            }
        }
        let menu = SettingPolicy.exposedSettings(from: parsed)
        var settings: [SafeDeviceSetting] = []
        for setting in menu {
            var value = L10n.text("Read error")
            var failed = true
            var payload = Data()
            payload.appendUInt32LE(setting.id)
            do {
                let bytes = try await Self.readSetting(client: client, payload: payload, timeout: .milliseconds(1100))
                value = setting.displayValue(for: bytes)
                failed = false
            } catch {
                failed = true
            }
            settings.append(SafeDeviceSetting(
                parameterID: setting.id,
                title: setting.name,
                value: value,
                options: setting.allowedValues,
                readFailed: failed
            ))
        }
        return SafeDeviceConfigurationSnapshot(menu: menu, settings: settings)
    }

    private static func readSetting(client: any DeviceClient, payload: Data, timeout: Duration) async throws -> Data {
        let operation = Task { try await client.request(group: 4, command: 0, payload: payload) }
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask { try await operation.value }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw NetworkTransportError.timeout
            }
            guard let first = try await group.next() else { throw NetworkTransportError.connectionFailed }
            group.cancelAll()
            operation.cancel()
            return first
        }
    }

    static func fallbackSettings() -> [SafeDeviceSetting]? {
        guard let parsed = bundledMenu() else { return nil }
        let menu = SettingPolicy.exposedSettings(from: parsed)
        guard !menu.isEmpty else { return nil }
        return menu.map { setting in
            SafeDeviceSetting(
                parameterID: setting.id,
                title: setting.name,
                value: L10n.text("Reading…"),
                options: setting.allowedValues,
                readFailed: false
            )
        }
    }

    private static func bundledMenu() -> [DeviceSetting]? {
        guard let url = Bundle.main.url(forResource: "CameraMenu", withExtension: "xml"),
              let data = try? Data(contentsOf: url),
              let parsed = try? MenuParser().parse(data) else { return nil }
        return parsed
    }
}

protocol BoundedDiagnosticsRunning: Sendable {
    func runKnownEndpoints() async -> [DeviceDiagnostic]
}

struct KnownEndpointDiagnostics: BoundedDiagnosticsRunning {
    func runKnownEndpoints() async -> [DeviceDiagnostic] {
        var results: [DeviceDiagnostic] = []
        for port: UInt16 in [8080, 8081] {
            guard let endpoint = try? DiagnosticEndpoint(host: DiagnosticEndpoint.deviceHost, port: port) else { continue }
            let probe = LocalNetworkDeviceProbe(host: endpoint.host, port: endpoint.port, timeout: .seconds(3))
            do {
                try await probe.probe()
                results.append(DeviceDiagnostic(name: endpoint.description, result: L10n.text("Reachable")))
            } catch is CancellationError {
                results.append(DeviceDiagnostic(name: endpoint.description, result: L10n.text("Cancelled")))
                break
            } catch {
                results.append(DeviceDiagnostic(name: endpoint.description, result: L10n.text("Unavailable")))
            }
        }
        return results
    }
}

enum AppDestination: Hashable, Sendable { case ride, library, device, more }

typealias AutomaticRecoverySleep = @Sendable (Duration) async throws -> Void

struct AutomaticRecoveryPolicy: Sendable {
    let maxAttempts: Int
    let delays: [Duration]

    static let resilient = AutomaticRecoveryPolicy(
        maxAttempts: 6,
        delays: [.seconds(2), .seconds(4), .seconds(8), .seconds(15)]
    )
}

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var rideState: RideConsoleState = .initial
    @Published private(set) var libraryState: LibraryState = .initial
    @Published private(set) var libraryDownloads: [String: IntercomDownloadUIState] = [:]
    @Published private(set) var libraryThumbnails: [Int: Data] = [:]
    @Published private(set) var isLibraryLoading = false
    @Published var cardCapacityGB: Int = CardCapacityStore.defaultGB
    @Published var cardSpaceAlertPresented = false
    @Published private(set) var cardSpaceWarningMessage = ""
    @Published var snapshotMessage: String?
    @Published private(set) var libraryDeleting: Set<String> = []
    @Published private(set) var isDeletingAll = false
    @Published private(set) var isFormattingCard = false
    @Published private(set) var storageIsCurrent = false
    @Published private(set) var cameraClockSyncedAt: Date?
    @Published private(set) var cameraClockSyncFailed = false
    @Published var libraryActionMessage: String?
    var transientMessage: String? { snapshotMessage ?? libraryActionMessage }
    @Published private(set) var remotePlaybackPresentation: RemotePlaybackPresentation?
    @Published private(set) var remotePlaybackState: RemotePlaybackUIState = .idle
    @Published var watchedVideo: WatchedIntercomVideo?
    @Published private(set) var deviceState: DeviceUIState = .initial
    @Published private(set) var settingsState: SettingsState = .initial
    @Published var moreSheet: MoreSheet?
    @Published var destination: AppDestination = .ride {
        didSet {
            if destination == .library {
                if remotePlaybackPresentation != nil { stopRemotePlayback() }
                loadLibrary()
            } else if destination == .ride {
                thumbnailBatchTask?.cancel()
                let thumbnailTask = thumbnailBatchTask
                let listingTask = libraryTask
                Task { [weak self] in
                    if let thumbnailTask { await thumbnailTask.value }
                    if let listingTask { await listingTask.value }
                    self?.autoStartPreviewIfAllowed()
                }
            }
        }
    }
    @Published var connectionSetup = ConnectionSetupState()

    let repository: DeviceRepository
    let connectionCoordinator: ConnectionCoordinator
    let preview: LivePreviewModel
    let bluetoothProbe: BluetoothCapabilityProbe

    private let configurationReader: any SafeDeviceConfigurationReading
    private let transactions: SettingTransactionService
    private let mediaLibrary: LocalMediaLibrary
    private let photoSaver: (any IntercomVideoPhotoSaving)?
    private let diagnostics: any BoundedDiagnosticsRunning
    private let failureAnnouncer: any PreRideFailureAnnouncing
    private let accessibilityAnnouncer: any AccessibilityAnnouncing
    private let passwordStore: any WiFiPasswordStoring
    private let pendingSettingStore: PendingSettingStore
    private let networkPathObserver: any NetworkPathObserving
    private let automaticRecoveryPolicy: AutomaticRecoveryPolicy
    private let automaticRecoverySleep: AutomaticRecoverySleep
    private var safeSettings: [SafeDeviceSetting] = []
    private var liveMenu: [DeviceSetting] = []
    private var pendingDocument: PendingSettingDocument = .empty
    private var pendingOutcomes: [UInt32: PendingSettingOutcome] = [:]
    private var settingsPhase: DeviceSettingsPhase = .idle
    private var transactionMessage: String?
    private var diagnosticItems: [DeviceDiagnostic] = []
    private var bluetoothEvidence = BluetoothEvidence.initial
    private var refreshTask: Task<Void, Never>?
    private var connectionSetupTask: Task<Void, Never>?
    private var passwordLoadTask: Task<Void, Never>?
    private var passwordLoadGeneration = 0
    private var diagnosticsTask: Task<Void, Never>?
    private var preparationTask: Task<Void, Never>?
    private var preparationGeneration = 0
    private var preRideCheck: PreRideCheckState = .idle
    private var storageVerification: DeviceStorageVerification = .unavailable
    private var remoteLibraryItems: [RemoteIntercomMediaItem] = []
    private var libraryTask: Task<Void, Never>?
    private var libraryGeneration = 0
    private var pendingLibraryReload = false
    private var backgroundDownloadTaskID: UIBackgroundTaskIdentifier = .invalid
    private var cardSpaceWarningActive = false
    private var remotePlaybackFileNum: UInt16?
    private let remoteCacheEnabled: Bool
    private static let lastStorageBytesKey = "microSD.lastUsedBytes"
    private static let lastStorageFileCountKey = "microSD.lastFileCount"

    private func libraryDiagnosticLog(_ message: String) {}
    private func playbackDiagnosticLog(_ message: String) {}
    private var downloadTasks: [String: Task<Void, Never>] = [:]
    private var pendingPhotoSaveURLs: [URL] = []
    private var photoSaveTask: Task<Void, Never>?
    private var pendingRefreshAfterDownloads = false
    private var hasActiveDownloads: Bool { !downloadTasks.isEmpty }
    private var thumbnailPendingIndices: Set<Int> = []
    private var thumbnailBatchTask: Task<Void, Never>?
    private var remotePlaybackTask: Task<Void, Never>?
    private var remotePlaybackSession: RTSPMJPEGPlaybackStreamSession?
    private let playbackFrameBuffer = PlaybackFrameBuffer()
    private var playbackResumeTask: Task<Void, Never>?
    private var playbackDisplayIndex: Int?
    private var pendingForwardTargetTime: TimeInterval?
    private var pendingResumeAfterForward = false
    private var followLatestWithoutDelay = false
    private var lastDisplayedIndex = 0
    private var playbackStreamEnded = false
    private var remotePlaybackGeneration = 0
    private var remotePlaybackPaused = false
    private var remotePlaybackLatestFrame: Data?
    private var previewSuppressedForCurrentConnection = false
    private var wasConnected = false
    private var isForegroundActive = false
    private var networkAvailability: NetworkPathAvailability = .unsatisfied
    private var automaticRecoveryTask: Task<Void, Never>?
    private var automaticRecoveryGeneration = 0
    private var subscriptions: Set<AnyCancellable> = []

    lazy var lifecycle = AppModelLifecycleCoordinator(
        coordinator: AppLifecycleCoordinator(
            cancelRefreshAndConnection: { [weak self] in await self?.cancelRefreshAndConnectionForLifecycle() },
            cancelBluetoothProbe: { [weak self] in self?.cancelBluetoothProbe() },
            cancelDiagnostics: { [weak self] in self?.cancelDiagnosticsForLifecycle() },
            cancelPreparation: { [weak self] in await self?.cancelPreparationForLifecycle() },
            cancelPreview: { [weak self] in await self?.preview.cancelAndWait() },
            clearTransientCredential: { [weak self] in self?.clearTransientCredential() }
        ),
        foregroundDidBecomeActive: { [weak self] in self?.foregroundDidBecomeActive() },
        backgroundDidBegin: { [weak self] in self?.backgroundDidBegin() }
    )

    init(
        repository: DeviceRepository,
        connectionCoordinator: ConnectionCoordinator,
        preview: LivePreviewModel,
        bluetoothProbe: BluetoothCapabilityProbe,
        configurationReader: any SafeDeviceConfigurationReading,
        transactions: SettingTransactionService,
        mediaLibrary: LocalMediaLibrary,
        photoSaver: (any IntercomVideoPhotoSaving)? = nil,
        diagnostics: any BoundedDiagnosticsRunning,
        failureAnnouncer: (any PreRideFailureAnnouncing)? = nil,
        accessibilityAnnouncer: (any AccessibilityAnnouncing)? = nil,
        passwordStore: (any WiFiPasswordStoring)? = nil,
        pendingSettingStore: PendingSettingStore = PendingSettingStore(),
        networkPathObserver: any NetworkPathObserving = InactiveNetworkPathObserver(),
        automaticRecoveryPolicy: AutomaticRecoveryPolicy = .resilient,
        automaticRecoverySleep: @escaping AutomaticRecoverySleep = { try await Task.sleep(for: $0) },
        remoteCacheEnabled: Bool = true
    ) {
        self.repository = repository
        self.connectionCoordinator = connectionCoordinator
        self.preview = preview
        self.bluetoothProbe = bluetoothProbe
        self.configurationReader = configurationReader
        self.transactions = transactions
        self.mediaLibrary = mediaLibrary
        self.photoSaver = photoSaver
        self.diagnostics = diagnostics
        self.failureAnnouncer = failureAnnouncer ?? AVSpeechPreRideFailureAnnouncer()
        self.accessibilityAnnouncer = accessibilityAnnouncer ?? SystemAccessibilityAnnouncer()
        self.passwordStore = passwordStore ?? KeychainWiFiPasswordStore()
        self.pendingSettingStore = pendingSettingStore
        self.networkPathObserver = networkPathObserver
        self.automaticRecoveryPolicy = automaticRecoveryPolicy
        self.automaticRecoverySleep = automaticRecoverySleep
        self.remoteCacheEnabled = remoteCacheEnabled
        cardCapacityGB = CardCapacityStore.load()
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.lastStorageBytesKey) != nil {
            let bytes = UInt64(max(0, defaults.integer(forKey: Self.lastStorageBytesKey)))
            let files = UInt16(clamping: defaults.integer(forKey: Self.lastStorageFileCountKey))
            storageVerification = .accessible(fileCount: files, usedBytes: bytes)
        }
        observeIntegrationServices()
        remap()
        let cached = remoteCacheEnabled ? RemoteLibraryCache.load() : []
        if !cached.isEmpty {
            remoteLibraryItems = cached
            for item in cached where libraryThumbnails[item.listingIndex] == nil {
                if let data = RemoteThumbnailCache.thumbnail(fileNum: item.fileNum) {
                    libraryThumbnails[item.listingIndex] = data
                }
            }
            libraryState = LibraryState.compose(local: mediaLibrary.scan(), remote: remoteLibraryItems)
        }
        Task { [weak self] in await self?.reloadPendingSettings() }
    }

    static func live() -> AppModel {
        let client = GPSocketClient(transport: NetworkGPSocketTransport())
        let repository = DeviceRepository(client: client)
        let coordinator = ConnectionCoordinator(joiner: WiFiJoinService(), probe: LocalNetworkDeviceProbe())
        return AppModel(
            repository: repository,
            connectionCoordinator: coordinator,
            preview: LivePreviewModel(capability: .production),
            bluetoothProbe: BluetoothCapabilityProbe(),
            configurationReader: SafeDeviceConfigurationReader(client: client),
            transactions: SettingTransactionService(client: client),
            mediaLibrary: LocalMediaLibrary(directory: appMediaDirectory()),
            photoSaver: PhotoLibraryVideoSaver(),
            diagnostics: KnownEndpointDiagnostics(),
            networkPathObserver: NetworkPathObserver()
        )
    }

    static func testing(
        client: any DeviceClient,
        accessibilityAnnouncer: (any AccessibilityAnnouncing)? = nil
    ) -> AppModel {
        let coordinator = ConnectionCoordinator(joiner: TestingWiFiJoiner(), probe: TestingNetworkProbe())
        return AppModel(
            repository: DeviceRepository(client: client, retryPolicy: .init(maxAttempts: 1, delays: [])),
            connectionCoordinator: coordinator,
            preview: LivePreviewModel(capability: .unavailable, session: nil),
            bluetoothProbe: BluetoothCapabilityProbe(),
            configurationReader: SafeDeviceConfigurationReader(client: client),
            transactions: SettingTransactionService(client: client, tokenKey: Data("AppModelTests".utf8)),
            mediaLibrary: LocalMediaLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent("R1PlusAppTests-Empty", isDirectory: true)),
            diagnostics: TestingDiagnostics(),
            accessibilityAnnouncer: accessibilityAnnouncer,
            passwordStore: InMemoryWiFiPasswordStore(),
            pendingSettingStore: PendingSettingStore(
                fileURL: FileManager.default.temporaryDirectory
                    .appendingPathComponent("R1PlusAppTests-Pending-\(UUID().uuidString).json")
            ),
            remoteCacheEnabled: false
        )
    }

    func loadLibrary() {
        startLibraryLoad(force: false)
    }

    private func startLibraryLoad(force: Bool) {
        libraryDiagnosticLog("loadLibrary force=\(force) taskNil=\(libraryTask == nil) destination=\(destination) state=\(repository.state)")
        if libraryTask != nil {
            if force { pendingLibraryReload = true }
            return
        }
        if hasActiveDownloads {
            pendingLibraryReload = true
            isLibraryLoading = false
            return
        }
        let local = mediaLibrary.scan()
        libraryState = LibraryState.compose(local: local, remote: remoteLibraryItems)
        guard case .connected = repository.state else {
            isLibraryLoading = false
            libraryDiagnosticLog("not connected -> clear remote")
            remoteLibraryItems = []
            lastKnownListing = .unavailable
            libraryThumbnails = [:]
            libraryState = LibraryState.compose(local: local, remote: [])
            return
        }
        libraryGeneration += 1
        let generation = libraryGeneration
        isLibraryLoading = true
        libraryTask = Task { [weak self] in
            guard let self else { return }
            let shouldResumePreview = self.previewShouldResumeAfterLibraryListing
            self.libraryDiagnosticLog("task gen=\(generation) current=\(self.libraryGeneration) resumePreview=\(shouldResumePreview) preview=\(self.preview.state)")
            if self.previewIsActive { await self.preview.stopAndWait() }
            self.libraryDiagnosticLog("after stop")
            let listing = await self.repository.storageReader.readListing()
            let restoredRecordMode = await self.repository.storageReader.didRestoreRecordModeAfterLastListing()
            self.libraryDiagnosticLog("listing=\(listing) restored=\(restoredRecordMode)")
            if self.libraryGeneration == generation {
                self.applyLibraryListing(listing, local: local)
                switch listing {
                case .available:
                    if self.libraryActionMessage == L10n.text("Could not read microSD listing. Check the camera Wi-Fi connection and try again.") {
                        self.libraryActionMessage = nil
                    }
                case .unavailable:
                    self.libraryActionMessage = L10n.text("Could not read microSD listing. Check the camera Wi-Fi connection and try again.")
                }
                self.libraryDiagnosticLog("applied remote=\(self.remoteLibraryItems.count) state=\(self.libraryState)")
                if restoredRecordMode {
                    self.resumePreviewAfterLibraryListing(if: shouldResumePreview)
                } else {
                    let recovered = await self.repository.storageReader.forceRecordModeAndRestartStreaming()
                    if recovered { self.resumePreviewAfterLibraryListing(if: shouldResumePreview) }
                }
                self.libraryTask = nil
                self.isLibraryLoading = false
                if self.pendingLibraryReload {
                    self.pendingLibraryReload = false
                    self.startLibraryLoad(force: false)
                } else {
                    self.startThumbnailBatchIfNeeded()
                }
            }
        }
    }

    private var previewIsActive: Bool {
        switch preview.state {
        case .starting, .live: return true
        case .idle, .stopped, .unavailable: return false
        }
    }

    private var previewShouldResumeAfterLibraryListing: Bool {
        guard destination == .ride,
              !lifecycle.isInBackground,
              !previewSuppressedForCurrentConnection,
              preview.capability.permitsPreview,
              case .connected = repository.state else { return false }
        switch preview.state {
        case .starting, .live: return true
        case .idle, .stopped, .unavailable: return false
        }
    }

    private func resumePreviewAfterLibraryListing(if shouldResume: Bool) {
        guard shouldResume, case .connected = repository.state else { return }
        autoStartPreviewIfAllowed()
    }

    func retryLibrary() { startLibraryLoad(force: true) }

    func startRemotePlayback(_ item: RemoteIntercomMediaItem) {
        guard !hasActiveDownloads else {
            libraryActionMessage = L10n.text("Download in progress. Try again when it finishes.")
            return
        }
        guard case .connected = repository.state else { return }
        if remotePlaybackPresentation != nil {
            stopRemotePlayback()
        }
        remotePlaybackGeneration += 1
        let generation = remotePlaybackGeneration
        playbackResumeTask?.cancel()
        playbackResumeTask = nil
        playbackDisplayIndex = nil
        pendingForwardTargetTime = nil
        pendingResumeAfterForward = false
        followLatestWithoutDelay = false
        lastDisplayedIndex = 0
        playbackStreamEnded = false
        playbackFrameBuffer.reset()
        remotePlaybackPaused = false
        remotePlaybackLatestFrame = nil
        remotePlaybackPresentation = RemotePlaybackPresentation(item: item)
        remotePlaybackState = .loading
        remotePlaybackFileNum = item.fileNum
        if let cached = PlaybackFrameCache.load(fileNum: Int(item.fileNum)), !cached.isEmpty {
            playbackFrameBuffer.reset()
            let base = ProcessInfo.processInfo.systemUptime
            playbackFrameBuffer.load(cached, baseTime: base)
            playbackStreamEnded = true
            remotePlaybackPaused = false
            followLatestWithoutDelay = false
            playbackDisplayIndex = 0
            lastDisplayedIndex = 0
            if let first = playbackFrameBuffer.frame(at: 0) {
                remotePlaybackLatestFrame = first.data
                remotePlaybackState = .playing(first.data)
                startBufferPlayback(from: 0)
            }
            remotePlaybackTask = nil
            return
        }
        let launched = Task { [weak self] in
            guard let self else { return }
            if let thumbnailTask = self.thumbnailBatchTask { await thumbnailTask.value }
            if let libraryTask = self.libraryTask { await libraryTask.value }
            if self.previewIsActive { await self.preview.stopAndWait() }
            guard self.remotePlaybackGeneration == generation else { return }
            let prepared = await self.repository.storageReader.preparePlaybackStream()
            guard prepared else {
                if self.remotePlaybackGeneration == generation {
                    self.remotePlaybackState = .failed(L10n.text("Preview unavailable"))
                    self.remotePlaybackTask = nil
                }
                return
            }
            let session = RTSPMJPEGPlaybackStreamSession()
            self.remotePlaybackSession = session
            do {
                try await session.start()
                guard self.remotePlaybackGeneration == generation else { return }
                let started = await self.repository.storageReader.sendStartPlaybackHeld(fileNum: item.fileNum)
                guard started else {
                    self.remotePlaybackState = .failed(L10n.text("Preview unavailable"))
                    await session.stop()
                    await self.repository.storageReader.endPlayback(fileExtension: item.fileExtensionByte)
                    self.remotePlaybackSession = nil
                    self.remotePlaybackTask = nil
                    return
                }
                while self.remotePlaybackGeneration == generation {
                    let frame = try await session.nextFrame()
                    guard self.remotePlaybackGeneration == generation else { break }
                    let data = frame.jpegData
                    let arrival = ProcessInfo.processInfo.systemUptime
                    let _ = self.playbackFrameBuffer.append(data, at: arrival)
                    let count = self.playbackFrameBuffer.count
                    let latestIndex = max(0, count - 1)
                    if let targetTime = self.pendingForwardTargetTime,
                       let targetIndex = self.playbackFrameBuffer.firstIndex(atOrAfter: targetTime),
                       let targetFrame = self.playbackFrameBuffer.frame(at: targetIndex) {
                        self.pendingForwardTargetTime = nil
                        self.playbackDisplayIndex = targetIndex
                        self.lastDisplayedIndex = targetIndex
                        self.remotePlaybackLatestFrame = targetFrame.data
                        if self.pendingResumeAfterForward {
                            self.pendingResumeAfterForward = false
                            self.remotePlaybackPaused = false
                            self.followLatestWithoutDelay = false
                            self.remotePlaybackState = .playing(targetFrame.data)
                            self.startBufferPlayback(from: targetIndex)
                        } else {
                            self.remotePlaybackState = .paused(targetFrame.data)
                        }
                        continue
                    }
                    if self.pendingForwardTargetTime != nil { continue }
                    if count == 1, !self.remotePlaybackPaused {
                        self.lastDisplayedIndex = 0
                        self.remotePlaybackLatestFrame = data
                        self.remotePlaybackState = .playing(data)
                        continue
                    }
                    if self.remotePlaybackPaused { continue }
                    if let displayIndex = self.playbackDisplayIndex, displayIndex < latestIndex {
                        continue
                    }
                    if self.playbackDisplayIndex != nil, let displayIndex = self.playbackDisplayIndex, displayIndex >= latestIndex {
                        self.playbackDisplayIndex = nil
                        self.followLatestWithoutDelay = true
                    }
                    if self.followLatestWithoutDelay {
                        self.lastDisplayedIndex = latestIndex
                        self.remotePlaybackLatestFrame = data
                        self.remotePlaybackState = .playing(data)
                    } else if let first = self.playbackFrameBuffer.frame(at: 0),
                              let latest = self.playbackFrameBuffer.latest(),
                              latest.time - first.time >= 10,
                              let delayedIndex = self.playbackFrameBuffer.firstIndex(atOrAfter: latest.time - 10),
                              let delayed = self.playbackFrameBuffer.frame(at: delayedIndex) {
                        self.lastDisplayedIndex = delayedIndex
                        self.remotePlaybackLatestFrame = delayed.data
                        self.remotePlaybackState = .playing(delayed.data)
                    }
                }
            } catch is CancellationError {
                // closed by user
            } catch RTSPError.deadlineExceeded {
                if self.remotePlaybackGeneration == generation {
                    if self.playbackFrameBuffer.count > 0 {
                        self.playbackStreamEnded = true
                        if let fileNum = self.remotePlaybackFileNum {
                            PlaybackFrameCache.save(fileNum: Int(fileNum), frames: self.playbackFrameBuffer.exportFrames())
                        }
                        self.pendingForwardTargetTime = nil
                        if self.remotePlaybackPaused {
                            if let existing = self.remotePlaybackLatestFrame {
                                self.remotePlaybackState = .paused(existing)
                            }
                        } else if let latest = self.playbackFrameBuffer.latest()?.data {
                            self.remotePlaybackPaused = true
                            self.playbackDisplayIndex = max(0, self.playbackFrameBuffer.count - 1)
                            self.lastDisplayedIndex = self.playbackDisplayIndex ?? 0
                            self.remotePlaybackLatestFrame = latest
                            self.remotePlaybackState = .paused(latest)
                        }
                    } else {
                        self.remotePlaybackPresentation = nil
                        self.remotePlaybackState = .idle
                    }
                }
            } catch {
                if self.remotePlaybackGeneration == generation {
                    self.remotePlaybackState = .failed(L10n.text("Preview unavailable"))
                }
            }
            await session.stop()
            await self.repository.storageReader.endPlayback(fileExtension: item.fileExtensionByte)
            if self.remotePlaybackSession === session { self.remotePlaybackSession = nil }
            if self.remotePlaybackGeneration == generation {
                self.remotePlaybackTask = nil
            }
        }
        remotePlaybackTask = launched
    }

    func toggleRemotePlaybackPause() {
        pendingForwardTargetTime = nil
        pendingResumeAfterForward = false
        switch remotePlaybackState {
        case let .playing(data):
            remotePlaybackPaused = true
            playbackResumeTask?.cancel()
            playbackResumeTask = nil
            let index = max(0, min(lastDisplayedIndex, playbackFrameBuffer.count - 1))
            playbackDisplayIndex = index
            remotePlaybackLatestFrame = data
            remotePlaybackState = .paused(data)
        case let .paused(data):
            remotePlaybackPaused = false
            let latestIndex = max(0, playbackFrameBuffer.count - 1)
            var index = playbackDisplayIndex ?? latestIndex
            if playbackStreamEnded, index >= latestIndex {
                index = 0
            }
            if index < latestIndex {
                playbackDisplayIndex = index
                followLatestWithoutDelay = false
                if let frame = playbackFrameBuffer.frame(at: index) {
                    lastDisplayedIndex = index
                    remotePlaybackLatestFrame = frame.data
                    remotePlaybackState = .playing(frame.data)
                }
                startBufferPlayback(from: index)
            } else {
                playbackDisplayIndex = nil
                followLatestWithoutDelay = true
                let latest = playbackFrameBuffer.latest()?.data ?? data
                remotePlaybackLatestFrame = latest
                remotePlaybackState = .playing(latest)
            }
        default:
            break
        }
    }

    func seekRemotePlayback(by seconds: Double) {
        let count = playbackFrameBuffer.count
        guard count > 0 else { return }
        pendingForwardTargetTime = nil
        pendingResumeAfterForward = false
        let currentIndex = playbackDisplayIndex ?? (followLatestWithoutDelay ? count - 1 : lastDisplayedIndex)
        guard let currentFrame = playbackFrameBuffer.frame(at: currentIndex) else { return }
        let latestIndex = count - 1
        let targetTime = currentFrame.time + seconds
        let latestTime = playbackFrameBuffer.latest()?.time ?? currentFrame.time
        if seconds > 0, targetTime > latestTime + 0.05, playbackStreamEnded {
            if let lastFrame = playbackFrameBuffer.latest()?.data {
                playbackResumeTask?.cancel()
                playbackResumeTask = nil
                remotePlaybackPaused = true
                playbackDisplayIndex = latestIndex
                lastDisplayedIndex = latestIndex
                remotePlaybackLatestFrame = lastFrame
                remotePlaybackState = .paused(lastFrame)
            }
            return
        }
        if seconds > 0, targetTime > latestTime + 0.05 {
            // Not buffered yet: remember target and keep receiving; jump as soon as it arrives.
            pendingForwardTargetTime = targetTime
            pendingResumeAfterForward = !remotePlaybackPaused
            playbackResumeTask?.cancel()
            playbackResumeTask = nil
            remotePlaybackPaused = true
            playbackDisplayIndex = currentIndex
            remotePlaybackState = .paused(currentFrame.data)
            return
        }
        let target = playbackFrameBuffer.index(offsetSeconds: seconds, from: currentIndex)
        guard let frame = playbackFrameBuffer.frame(at: target) else { return }
        playbackResumeTask?.cancel()
        playbackResumeTask = nil
        playbackDisplayIndex = target
        lastDisplayedIndex = target
        remotePlaybackLatestFrame = frame.data
        if target >= latestIndex {
            if remotePlaybackPaused {
                remotePlaybackState = .paused(frame.data)
            } else {
                playbackDisplayIndex = nil
                followLatestWithoutDelay = true
                remotePlaybackState = .playing(frame.data)
            }
            return
        }
        followLatestWithoutDelay = false
        if remotePlaybackPaused {
            remotePlaybackState = .paused(frame.data)
        } else {
            remotePlaybackState = .playing(frame.data)
            startBufferPlayback(from: target)
        }
    }

    private func startBufferPlayback(from startIndex: Int) {
        playbackResumeTask?.cancel()
        playbackResumeTask = Task { [weak self] in
            guard let self else { return }
            var index = startIndex
            while !Task.isCancelled {
                let count = self.playbackFrameBuffer.count
                let latestIndex = max(0, count - 1)
                if index >= latestIndex {
                    self.playbackDisplayIndex = nil
                    self.followLatestWithoutDelay = true
                    if let latest = self.playbackFrameBuffer.latest()?.data {
                        self.remotePlaybackLatestFrame = latest
                        if self.playbackStreamEnded {
                            self.remotePlaybackPaused = true
                            self.playbackDisplayIndex = latestIndex
                            self.lastDisplayedIndex = latestIndex
                            self.remotePlaybackState = .paused(latest)
                        } else {
                            self.remotePlaybackState = self.remotePlaybackPaused ? .paused(latest) : .playing(latest)
                        }
                    }
                    self.playbackResumeTask = nil
                    return
                }
                if let frame = self.playbackFrameBuffer.frame(at: index) {
                    self.playbackDisplayIndex = index
                    self.lastDisplayedIndex = index
                    self.remotePlaybackLatestFrame = frame.data
                    if self.remotePlaybackPaused {
                        self.remotePlaybackState = .paused(frame.data)
                    } else {
                        self.remotePlaybackState = .playing(frame.data)
                    }
                }
                index += 1
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    func stopRemotePlayback() {
        remotePlaybackGeneration += 1
        remotePlaybackPresentation = nil
        remotePlaybackState = .idle
        remotePlaybackPaused = false
        remotePlaybackLatestFrame = nil
        playbackResumeTask?.cancel()
        playbackResumeTask = nil
        playbackDisplayIndex = nil
        pendingForwardTargetTime = nil
        pendingResumeAfterForward = false
        let session = remotePlaybackSession
        Task { await session?.stop() }
    }

    func requestIntercomThumbnail(_ item: RemoteIntercomMediaItem) {
        let index = item.listingIndex
        guard libraryThumbnails[index] == nil else { return }
        if let cached = RemoteThumbnailCache.thumbnail(fileNum: item.fileNum) {
            libraryThumbnails[index] = cached
            return
        }
        guard remotePlaybackPresentation == nil else { return }
        guard case .connected = repository.state else { return }
        thumbnailPendingIndices.insert(index)
        guard !hasActiveDownloads else { return }
        startThumbnailBatchIfNeeded()
    }

    private func startThumbnailBatchIfNeeded() {
        guard thumbnailBatchTask == nil,
              !thumbnailPendingIndices.isEmpty,
              !hasActiveDownloads,
              destination == .library,
              remotePlaybackPresentation == nil,
              case .connected = repository.state else { return }
        thumbnailBatchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self else { return }
            while !self.thumbnailPendingIndices.isEmpty, !Task.isCancelled {
                if let libraryTask = self.libraryTask { await libraryTask.value }
                guard self.remotePlaybackPresentation == nil, case .connected = self.repository.state else { break }
                let batch = Array(self.thumbnailPendingIndices.prefix(24))
                self.thumbnailPendingIndices.subtract(batch)
                let shouldResumePreview = self.previewShouldResumeAfterLibraryListing
                if self.previewIsActive { await self.preview.stopAndWait() }
                let fileNums = Dictionary(uniqueKeysWithValues: self.remoteLibraryItems.map { ($0.listingIndex, $0.fileNum) })
                let thumbnails = await self.repository.storageReader.readThumbnails(indices: batch) { [weak self] index, data in
                    if let fileNum = fileNums[index] { RemoteThumbnailCache.store(data, fileNum: fileNum) }
                    Task { @MainActor [weak self] in self?.libraryThumbnails[index] = data }
                }
                let restored = await self.repository.storageReader.didRestoreRecordModeAfterLastListing()
                for (index, data) in thumbnails {
                    self.libraryThumbnails[index] = data
                    if let fileNum = fileNums[index] { RemoteThumbnailCache.store(data, fileNum: fileNum) }
                }
                if restored {
                    self.resumePreviewAfterLibraryListing(if: shouldResumePreview)
                } else {
                    _ = await self.repository.storageReader.forceRecordModeAndRestartStreaming()
                }
                if !self.thumbnailPendingIndices.isEmpty {
                    try? await Task.sleep(for: .milliseconds(350))
                }
            }
            self.thumbnailBatchTask = nil
        }
    }

    private func updateDownloadRuntimeState() {
        let active = hasActiveDownloads
        UIApplication.shared.isIdleTimerDisabled = active
        if active {
            beginDownloadBackgroundTaskIfNeeded()
            return
        }
        endDownloadBackgroundTaskIfNeeded()
        guard !lifecycle.isInBackground else { return }
        if pendingRefreshAfterDownloads {
            pendingRefreshAfterDownloads = false
            startRefresh()
            return
        }
        if destination == .ride {
            autoStartPreviewIfAllowed()
        } else if destination == .library {
            if pendingLibraryReload {
                pendingLibraryReload = false
                startLibraryLoad(force: false)
            } else {
                startThumbnailBatchIfNeeded()
            }
        }
    }

    private func beginDownloadBackgroundTaskIfNeeded() {
        guard backgroundDownloadTaskID == .invalid else { return }
        backgroundDownloadTaskID = UIApplication.shared.beginBackgroundTask(withName: "R1PlusDownloads") { [weak self] in
            Task { @MainActor in self?.expireDownloadBackgroundTask() }
        }
    }

    private func expireDownloadBackgroundTask() {
        guard backgroundDownloadTaskID != .invalid else { return }
        let taskID = backgroundDownloadTaskID
        backgroundDownloadTaskID = .invalid
        UIApplication.shared.endBackgroundTask(taskID)
        for task in downloadTasks.values { task.cancel() }
    }

    private func endDownloadBackgroundTaskIfNeeded() {
        guard backgroundDownloadTaskID != .invalid, downloadTasks.isEmpty else { return }
        let taskID = backgroundDownloadTaskID
        backgroundDownloadTaskID = .invalid
        UIApplication.shared.endBackgroundTask(taskID)
    }

    func deleteAllIntercomItems() {
        guard case .connected = repository.state else {
            libraryActionMessage = L10n.text("Connect to R1-Plus to delete recordings.")
            return
        }
        guard !isDeletingAll else { return }
        guard !hasActiveDownloads else {
            libraryActionMessage = L10n.text("Download in progress. Try again when it finishes.")
            return
        }
        let targets = remoteLibraryItems
        guard !targets.isEmpty else { return }
        isDeletingAll = true
        libraryActionMessage = nil
        Task { [weak self] in
            guard let self else { return }
            if self.remotePlaybackPresentation != nil { self.stopRemotePlayback() }
            if self.previewIsActive { await self.preview.stopAndWait() }
            // Probe with one file first: some firmware ACKs deletes without removing data.
            let first = targets[0]
            let probe = await self.repository.storageReader.deleteFiles(fileNums: [first.fileNum])
            if !probe.restored { _ = await self.repository.storageReader.recoverStuckPlaybackModeIfNeeded() }
            try? await Task.sleep(for: .milliseconds(900))
            var fresh = self.normalizedListing(await self.repository.storageReader.readListing())
            if self.listingStillContains(first.fileNum, fresh) || !probe.acknowledged.contains(first.fileNum) {
                self.isDeletingAll = false
                self.libraryActionMessage = L10n.text("This R1-Plus firmware acknowledges delete but does not remove recordings. Format the microSD from the camera menu.")
                return
            }
            let rest = Array(targets.dropFirst())
            var acknowledged = probe.acknowledged
            if !rest.isEmpty {
                let batch = await self.repository.storageReader.deleteFiles(fileNums: rest.map(\.fileNum))
                acknowledged.formUnion(batch.acknowledged)
                if !batch.restored { _ = await self.repository.storageReader.recoverStuckPlaybackModeIfNeeded() }
                try? await Task.sleep(for: .milliseconds(900))
                fresh = self.normalizedListing(await self.repository.storageReader.readListing())
            }
            let oldByFile = Dictionary(uniqueKeysWithValues: targets.map { ($0.fileNum, self.libraryThumbnails[$0.listingIndex]) })
            var deletedCount = 0
            if case let .available(items, usedBytes) = fresh {
                let remainingNums = Set(items.map(\.fileNum))
                deletedCount = targets.filter { !remainingNums.contains($0.fileNum) }.count
                if deletedCount > 0, deletedCount >= targets.count - 1 || acknowledged.count == targets.count {
                    // Refresh UI/caches from the fresh listing.
                    for item in targets where !remainingNums.contains(item.fileNum) {
                        RemoteThumbnailCache.remove(fileNum: item.fileNum)
                        PlaybackFrameCache.remove(fileNum: Int(item.fileNum))
                    }
                    self.remoteLibraryItems = items
                    self.libraryThumbnails = [:]
                    for item in items {
                        if let data = oldByFile[item.fileNum] ?? nil { self.libraryThumbnails[item.listingIndex] = data }
                    }
                    RemoteLibraryCache.save(items)
                    self.storageVerification = .accessible(fileCount: UInt16(clamping: items.count), usedBytes: usedBytes)
                    self.storageIsCurrent = true
                    UserDefaults.standard.set(Int(clamping: usedBytes), forKey: Self.lastStorageBytesKey)
                    UserDefaults.standard.set(items.count, forKey: Self.lastStorageFileCountKey)
                }
            }
            self.isDeletingAll = false
            self.refreshCardSpaceWarning()
            self.libraryState = LibraryState.compose(local: self.mediaLibrary.scan(), remote: self.remoteLibraryItems)
            self.libraryActionMessage = deletedCount > 0
                ? L10n.format("Deleted %d recordings from microSD.", deletedCount)
                : L10n.text("This R1-Plus firmware acknowledges delete but does not remove recordings. Format the microSD from the camera menu.")
        }
    }

    private func listingStillContains(_ fileNum: UInt16, _ listing: DeviceMediaListing) -> Bool {
        switch listing {
        case let .available(items, _): return items.contains { $0.fileNum == fileNum }
        case .unavailable: return true
        }
    }

    func setCardCapacity(_ gb: Int) {
        guard CardCapacityOption(rawValue: gb) != nil else { return }
        cardCapacityGB = gb
        CardCapacityStore.save(gb)
        refreshCardSpaceWarning()
        remap()
    }

    private func refreshCardSpaceWarning() {
        guard case let .accessible(_, usedBytes) = storageVerification else {
            cardSpaceWarningActive = false
            cardSpaceWarningMessage = ""
            return
        }
        let total = max(UInt64(1), CardCapacityOption.bytes(forGB: cardCapacityGB))
        let ratio = Double(usedBytes) / Double(total)
        if ratio >= 0.95 {
            let usedText = AppStateMapper.storageUsedGB(usedBytes: usedBytes, locale: .current)
            let capacityText = CardCapacityOption.label(forGB: cardCapacityGB)
            let percent = Int((ratio * 100).rounded())
            cardSpaceWarningMessage = L10n.format("microSD is at %d%% of %@ (%@ used). Delete recordings from the card to free space.", percent, capacityText, usedText)
            if !cardSpaceWarningActive { cardSpaceAlertPresented = true }
            cardSpaceWarningActive = true
        } else {
            cardSpaceWarningActive = false
            cardSpaceWarningMessage = ""
        }
    }

    func clearTransientMessage() {
        snapshotMessage = nil
        libraryActionMessage = nil
    }

    func makeUserConfigFile() -> URL? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let target = formatter.string(from: Date())
        let text = """
        # FreedConn R1-Plus time-sync preparation
        # Preview this file before manually copying it to removable media.
        # No verified live time-sync protocol exists in the available task evidence.
        target_time_utc=\(target)
        """
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let url = directory.appendingPathComponent("userconfig.txt")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: url.path) {
                let stamp = Int(Date().timeIntervalSince1970)
                let alternate = directory.appendingPathComponent("userconfig-\(stamp).txt")
                try Data(text.utf8).write(to: alternate, options: [.withoutOverwriting])
                return alternate
            }
            try Data(text.utf8).write(to: url, options: [.withoutOverwriting])
            return url
        } catch {
            return nil
        }
    }

    func capturePlaybackFrame() {
        let data: Data?
        switch remotePlaybackState {
        case let .playing(frame), let .paused(frame): data = frame
        default: data = remotePlaybackLatestFrame
        }
        guard let data else { return }
        saveSnapshotJPEG(data)
    }

    private func saveSnapshotJPEG(_ jpegData: Data) {
        let directory = mediaLibrary.directory
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "capture-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(6)).jpg"
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(name)
            try jpegData.write(to: url, options: [.withoutOverwriting])
            libraryState = LibraryState.compose(local: mediaLibrary.scan(), remote: remoteLibraryItems)
            snapshotMessage = L10n.text("Snapshot saved to Library")
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            snapshotMessage = L10n.text("Snapshot could not be saved")
        }
    }

    func formatIntercomCard() {
        guard case .connected = repository.state else {
            libraryActionMessage = L10n.text("Connect to R1-Plus to delete recordings.")
            return
        }
        guard !isFormattingCard else { return }
        guard !hasActiveDownloads else {
            libraryActionMessage = L10n.text("Download in progress. Try again when it finishes.")
            return
        }
        isFormattingCard = true
        libraryActionMessage = L10n.text("Formatting microSD card… Keep the camera powered on.")
        Task { [weak self] in
            guard let self else { return }
            if self.remotePlaybackPresentation != nil { self.stopRemotePlayback() }
            if self.previewIsActive { await self.preview.stopAndWait() }
            let formatted = await self.repository.storageReader.formatCard()
            self.isFormattingCard = false
            if formatted {
                let clockSynced = await self.repository.storageReader.syncClock()
                self.cameraClockSyncedAt = clockSynced ? Date() : nil
                self.cameraClockSyncFailed = !clockSynced
                let cleared = self.remoteLibraryItems
                for item in cleared {
                    RemoteThumbnailCache.remove(fileNum: item.fileNum)
                    PlaybackFrameCache.remove(fileNum: Int(item.fileNum))
                }
                self.remoteLibraryItems = []
                self.libraryThumbnails = [:]
                RemoteLibraryCache.save([])
                self.storageVerification = await self.repository.storageReader.read()
                self.storageIsCurrent = true
                if case let .accessible(files, used) = self.storageVerification {
                    UserDefaults.standard.set(Int(clamping: used), forKey: Self.lastStorageBytesKey)
                    UserDefaults.standard.set(Int(files), forKey: Self.lastStorageFileCountKey)
                }
                self.refreshCardSpaceWarning()
                self.libraryState = LibraryState.compose(local: self.mediaLibrary.scan(), remote: [])
                self.libraryActionMessage = L10n.text("microSD card formatted")
            } else {
                _ = await self.repository.storageReader.forceRecordModeAndRestartStreaming()
                self.libraryActionMessage = L10n.text("microSD card could not be formatted")
            }
        }
    }

    func deleteLocalItem(_ item: LocalMediaItem) {
        let directory = mediaLibrary.directory.standardizedFileURL
        let file = item.fileURL.standardizedFileURL
        guard file.deletingLastPathComponent() == directory else { return }
        do {
            try FileManager.default.removeItem(at: file)
            libraryActionMessage = L10n.text("Recording deleted from app")
            libraryState = LibraryState.compose(local: mediaLibrary.scan(), remote: remoteLibraryItems)
            Task { await LibraryThumbnailCache.shared.remove(id: item.id) }
        } catch {
            libraryActionMessage = L10n.text("Recording could not be deleted")
        }
    }

    func syncCameraClockNow() {
        guard case .connected = repository.state else {
            transactionMessage = L10n.text("Connect to R1-Plus to synchronize the camera clock.")
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let ok = await self.repository.storageReader.syncClock()
            self.cameraClockSyncedAt = ok ? Date() : nil
            self.cameraClockSyncFailed = !ok
            if !ok {
                self.transactionMessage = L10n.text("Could not synchronize the camera clock.")
            }
        }
    }

    func captureLiveSnapshot() {
        guard case let .live(jpegData, _, _) = preview.state else { return }
        let directory = mediaLibrary.directory
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "capture-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(6)).jpg"
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(name)
            try jpegData.write(to: url, options: [.withoutOverwriting])
            libraryState = LibraryState.compose(local: mediaLibrary.scan(), remote: remoteLibraryItems)
            snapshotMessage = L10n.text("Snapshot saved to Library")
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        } catch {
            snapshotMessage = L10n.text("Snapshot could not be saved")
        }
    }

    func deleteIntercomItem(_ item: RemoteIntercomMediaItem) {
        guard case .connected = repository.state else {
            libraryActionMessage = L10n.text("Connect to R1-Plus to delete recordings.")
            return
        }
        guard !libraryDeleting.contains(item.id) else { return }
        guard !hasActiveDownloads else {
            libraryActionMessage = L10n.text("Download in progress. Try again when it finishes.")
            return
        }
        libraryDeleting.insert(item.id)
        libraryActionMessage = nil
        Task { [weak self] in
            guard let self else { return }
            if self.remotePlaybackPresentation != nil { self.stopRemotePlayback() }
            if self.previewIsActive { await self.preview.stopAndWait() }
            let outcome = await self.repository.storageReader.deleteFiles(fileNums: [item.fileNum])
            if !outcome.restored { _ = await self.repository.storageReader.forceRecordModeAndRestartStreaming() }
            try? await Task.sleep(for: .milliseconds(900))
            let fresh = self.normalizedListing(await self.repository.storageReader.readListing())
            self.libraryDeleting.remove(item.id)
            let removed: Bool
            switch fresh {
            case let .available(items, _):
                removed = !items.contains { $0.fileNum == item.fileNum }
                if removed {
                    self.remoteLibraryItems = items
                    self.libraryThumbnails = [:]
                    for remaining in items {
                        if let data = RemoteThumbnailCache.thumbnail(fileNum: remaining.fileNum) {
                            self.libraryThumbnails[remaining.listingIndex] = data
                        }
                    }
                    RemoteLibraryCache.save(items)
                }
            case .unavailable:
                removed = false
            }
            if removed {
                RemoteThumbnailCache.remove(fileNum: item.fileNum)
                PlaybackFrameCache.remove(fileNum: Int(item.fileNum))
                self.libraryState = LibraryState.compose(local: self.mediaLibrary.scan(), remote: self.remoteLibraryItems)
            } else {
                self.libraryActionMessage = L10n.text("This R1-Plus firmware acknowledges delete but does not remove recordings. Format the microSD from the camera menu.")
            }
        }
    }

    func startIntercomDownload(_ item: RemoteIntercomMediaItem) {
        guard case .connected = repository.state else {
            libraryDownloads[item.id] = .failed(message: L10n.text("Connect to R1-Plus to download recordings."))
            return
        }
        guard downloadTasks[item.id] == nil else { return }
        libraryDownloads[item.id] = .downloading(progress: 0)
        let shouldResumePreview = previewShouldResumeAfterLibraryListing
        let directory = mediaLibrary.directory
        let priorLibraryTask = libraryTask
        let priorRefreshTask = refreshTask
        thumbnailBatchTask?.cancel()
        let priorThumbnailTask = thumbnailBatchTask
        let task = Task { [weak self] in
            guard let self else { return }
            if shouldResumePreview { await self.preview.stopAndWait() }
            if let priorRefreshTask { await priorRefreshTask.value }
            if let priorLibraryTask { await priorLibraryTask.value }
            if let priorThumbnailTask { await priorThumbnailTask.value }
            if Task.isCancelled {
                self.finishIntercomDownload(item: item, outcome: .cancelled, restored: true)
                return
            }
            let downloadIndex = max(0, Int(item.fileNum) - 1)
            let outcome = await self.repository.storageReader.download(
                index: downloadIndex,
                fileName: item.name,
                expectedSize: item.sizeBytes,
                timestamp: Date(),
                destinationDirectory: directory,
                onProgress: { [weak self] bytes in
                    let progress: Double? = item.sizeBytes > 0
                        ? min(1, Double(bytes) / Double(item.sizeBytes))
                        : nil
                    Task { @MainActor [weak self] in
                        guard let self, case .downloading = self.libraryDownloads[item.id] else { return }
                        self.libraryDownloads[item.id] = .downloading(progress: progress)
                    }
                }
            )
            let restored = await self.repository.storageReader.didRestoreRecordModeAfterLastListing()
            self.finishIntercomDownload(item: item, outcome: outcome, restored: restored)
        }
        downloadTasks[item.id] = task
        updateDownloadRuntimeState()
    }

    private func finishIntercomDownload(item: RemoteIntercomMediaItem, outcome: IntercomDownloadOutcome, restored: Bool) {
        downloadTasks[item.id] = nil
        switch outcome {
        case let .success(url):
            libraryDownloads[item.id] = nil
            remoteLibraryItems.removeAll { $0.id == item.id }
            if case let .available(items, used) = lastKnownListing {
                lastKnownListing = .available(items: items.filter { $0.id != item.id }, usedBytes: used)
            }
            libraryState = LibraryState.compose(local: mediaLibrary.scan(), remote: remoteLibraryItems)
            applyLibraryListing(lastKnownListing, local: nil)
            enqueuePhotoSave(url)
        case .cancelled:
            libraryDownloads[item.id] = nil
        case .unavailable:
            libraryDownloads[item.id] = .failed(message: L10n.text("Download failed."))
        }
        if !restored {
            Task { [weak self] in
                _ = await self?.repository.storageReader.forceRecordModeAndRestartStreaming()
            }
        }
        updateDownloadRuntimeState()
    }

    func cancelIntercomDownload(_ item: RemoteIntercomMediaItem) {
        guard let task = downloadTasks[item.id] else { return }
        task.cancel()
        if case .downloading = libraryDownloads[item.id] { libraryDownloads[item.id] = nil }
        // Keep the task entry until DeviceStorageReader restores record mode.
    }

    private var lastKnownListing: DeviceMediaListing = .unavailable

    private static let cameraClockOffsetKey = "camera.clockOffsetSeconds"
    private static let cameraLastRawNewestKey = "camera.lastRawNewest"

    private func normalizedListing(_ listing: DeviceMediaListing) -> DeviceMediaListing {
        guard case let .available(items, usedBytes) = listing,
              let newestRaw = items.map(\.timestamp).max() else { return listing }
        let now = Date()
        let defaults = UserDefaults.standard
        let hasStoredOffset = defaults.object(forKey: Self.cameraClockOffsetKey) != nil
        var offset = defaults.double(forKey: Self.cameraClockOffsetKey)
        let lastRaw = defaults.object(forKey: Self.cameraLastRawNewestKey) as? TimeInterval
        let rawEpoch = newestRaw.timeIntervalSince1970
        if abs(now.timeIntervalSince(newestRaw)) <= 24 * 60 * 60 {
            offset = 0
        } else if !hasStoredOffset {
            offset = now.timeIntervalSince(newestRaw)
        } else if let lastRaw, rawEpoch < lastRaw - 3600, rawEpoch < now.timeIntervalSince1970 - 24 * 60 * 60 {
            offset = now.timeIntervalSince(newestRaw)
        }
        defaults.set(offset, forKey: Self.cameraClockOffsetKey)
        defaults.set(rawEpoch, forKey: Self.cameraLastRawNewestKey)
        guard abs(offset) > 1 else {
            return .available(items: items, usedBytes: usedBytes)
        }
        let adjusted = items.map { item in
            RemoteIntercomMediaItem(
                listingIndex: item.listingIndex,
                fileNum: item.fileNum,
                name: item.name,
                kind: item.kind,
                timestamp: item.timestamp.addingTimeInterval(offset),
                sizeBytes: item.sizeBytes
            )
        }
        return .available(items: adjusted, usedBytes: usedBytes)
    }

    private func applyLibraryListing(_ listing: DeviceMediaListing, local: LibraryState? = nil) {
        let localState = local ?? mediaLibrary.scan()
        let normalized = normalizedListing(listing)
        lastKnownListing = normalized
        switch normalized {
        case .unavailable:
            break
        case let .available(items, _):
            if remoteCacheEnabled { RemoteLibraryCache.save(items) }
            remoteLibraryItems = items.filter { !localFileExists(named: $0.name) }
        }
        for item in remoteLibraryItems where libraryThumbnails[item.listingIndex] == nil {
            if let cached = RemoteThumbnailCache.thumbnail(fileNum: item.fileNum) {
                libraryThumbnails[item.listingIndex] = cached
            }
        }
        libraryState = LibraryState.compose(local: localState, remote: remoteLibraryItems)
    }

    private func localFileExists(named name: String) -> Bool {
        guard name == URL(fileURLWithPath: name).lastPathComponent else { return false }
        let url = mediaLibrary.directory.appendingPathComponent(name)
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    func runPlaybackOnlyDiagnosticProbe() async {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var lines: [String] = []
        for _ in 0..<40 {
            if case .connected = repository.state { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        lines.append("state=\(repository.state)")
        await preview.stopAndWait()
        try? await Task.sleep(for: .milliseconds(400))
        let reader = repository.storageReader
        let prepared = await reader.preparePlaybackStream()
        lines.append("prepare=\(prepared) diag=\(await reader.playbackDiagnostic())")
        if prepared {
            let session = RTSPMJPEGPlaybackStreamSession { message in
                let url = docs.appendingPathComponent("probe-rtsp.txt")
                let line = "\(Date().timeIntervalSince1970) \(message)\n"
                if let h = try? FileHandle(forWritingTo: url) { try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)); try? h.close() } else { try? Data(line.utf8).write(to: url) }
            }
            var held: PersistentGPSocketConnection?
            do {
                try await session.start()
                lines.append("rtsp playing (before StartPlayback)")
                let connection = PersistentGPSocketConnection()
                held = connection
                var payload = Data()
                payload.appendUInt16LE(1)
                let request = try GPSocketCodec.encodeRequest(group: 3, command: 0, payload: payload)
                _ = try await connection.exchange(request, expected: GPSocketCommand(group: 3, command: 0))
                lines.append("StartPlayback ack on held TCP")
                let frame = try await session.nextFrame()
                lines.append("frame bytes=\(frame.jpegData.count) w=\(frame.width) h=\(frame.height) ui=\(UIImage(data: frame.jpegData) != nil)")
                try? frame.jpegData.write(to: docs.appendingPathComponent("probe-frame.bin"))
            } catch {
                lines.append("error=\(error)")
            }
            await session.stop()
            held?.close()
            try? await Task.sleep(for: .milliseconds(500))
            await reader.endPlayback(fileExtension: 0x41)
            lines.append("endPlayback restored=\(await reader.didRestoreRecordModeAfterLastListing())")
        }
        try? lines.joined(separator: "\n").write(to: docs.appendingPathComponent("probe-result.txt"), atomically: true, encoding: .utf8)
    }

    #if DEBUG
    func runLibraryUIDiagnosticProbe() async {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        for _ in 0..<40 {
            if case .connected = repository.state { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        destination = .library
        for _ in 0..<40 {
            if !libraryState.remoteItems.isEmpty, libraryThumbnails.count >= 4 { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        try? await Task.sleep(for: .seconds(2))
        let lines = [
            "state=\(repository.state)",
            "destination=\(destination)",
            "remote=\(libraryState.remoteItems.count)",
            "thumbs=\(libraryThumbnails.count)",
            "preview=\(preview.state)",
            "libraryTaskNil=\(libraryTask == nil)",
            "thumbTaskNil=\(thumbnailBatchTask == nil)",
            "pending=\(thumbnailPendingIndices.count)"
        ]
        try? lines.joined(separator: "\n").write(to: docs.appendingPathComponent("ui-result.txt"), atomically: true, encoding: .utf8)
    }

    func runStoragePlaybackDiagnosticProbe() async {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var lines: [String] = []
        for _ in 0..<40 {
            if case .connected = repository.state { break }
            try? await Task.sleep(for: .milliseconds(500))
        }
        lines.append("state=\(repository.state)")
        await preview.stopAndWait()
        try? await Task.sleep(for: .milliseconds(300))
        let reader = repository.storageReader
        let listing = await reader.readListing()
        var first: RemoteIntercomMediaItem?
        if case let .available(items, _) = listing {
            first = items.first
            lines.append("listing=\(items.count)")
        } else {
            lines.append("listing=-1")
        }
        let t1 = await reader.readThumbnails(indices: [0], indexOffset: 1)
        lines.append("thumbOffset1=\(t1.mapValues { $0.count }) valid=\(t1.values.first.map { UIImage(data: $0) != nil } ?? false)")
        let t0 = await reader.readThumbnails(indices: [0], indexOffset: 0)
        lines.append("thumbOffset0=\(t0.mapValues { $0.count }) valid=\(t0.values.first.map { UIImage(data: $0) != nil } ?? false)")
        if let data = t1.values.first ?? t0.values.first { try? data.write(to: docs.appendingPathComponent("probe-thumb.bin")) }
        if let first {
            let begun = await reader.beginPlayback(fileNum: first.fileNum)
            let diag = await reader.playbackDiagnostic()
            lines.append("beginPlayback=\(begun) diag=\(diag) fileNum=\(first.fileNum)")
            if begun {
                try? await Task.sleep(for: .milliseconds(400))
                let session = RTSPMJPEGPlaybackStreamSession { message in
                    let url = docs.appendingPathComponent("probe-rtsp.txt")
                    let line = "\(Date().timeIntervalSince1970) \(message)\n"
                    if let h = try? FileHandle(forWritingTo: url) { try? h.seekToEnd(); try? h.write(contentsOf: Data(line.utf8)); try? h.close() } else { try? Data(line.utf8).write(to: url) }
                }
                do {
                    try await session.start()
                    lines.append("rtsp started")
                    let frame = try await session.nextFrame()
                    let valid = UIImage(data: frame.jpegData) != nil
                    lines.append("frame bytes=\(frame.jpegData.count) w=\(frame.width) h=\(frame.height) ui=\(valid)")
                    try? frame.jpegData.write(to: docs.appendingPathComponent("probe-frame.bin"))
                } catch {
                    lines.append("rtsp error=\(error)")
                }
                await session.stop()
                try? await Task.sleep(for: .milliseconds(500))
                await reader.endPlayback(fileExtension: first.fileExtensionByte)
                let restored = await reader.didRestoreRecordModeAfterLastListing()
                lines.append("endPlayback restored=\(restored)")
            }
        }
        try? lines.joined(separator: "\n").write(to: docs.appendingPathComponent("probe-result.txt"), atomically: true, encoding: .utf8)
    }
    #endif

    func presentSanitizedReport() {
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "R1-Plus Ride Console"
        let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? settingsState.version
        moreSheet = .sanitizedReport(SanitizedReport.make(
            appName: appName,
            appVersion: appVersion,
            iOSVersion: UIDevice.current.systemVersion,
            connection: repository.state,
            settingsPhase: settingsPhase,
            pendingCount: pendingDocument.pending.count,
            diagnostics: diagnosticItems,
            bluetoothProfileLabels: bluetoothEvidence.verifiedProfiles,
            batteryState: bluetoothEvidence.batteryState,
            storage: storageVerification
        ))
    }

    func presentLocalStorage() {
        moreSheet = .localStorage(mediaLibrary.storageUsage())
    }

    func refreshLocalStorage() {
        moreSheet = .localStorage(mediaLibrary.storageUsage())
    }

    func presentConnectionSetup() {
        supersedeAutomaticRecovery()
        connectionSetup.isPresented = true
        connectionSetup.phase = .idle
        passwordLoadGeneration += 1
        let ownedGeneration = passwordLoadGeneration
        passwordLoadTask?.cancel()
        passwordLoadTask = Task { [weak self] in
            await self?.loadSavedWiFiPassword(generation: ownedGeneration)
        }
    }

    func loadSavedWiFiPassword() async {
        passwordLoadGeneration += 1
        await loadSavedWiFiPassword(generation: passwordLoadGeneration)
    }

    private func loadSavedWiFiPassword(generation: Int) async {
        do {
            let password = try await passwordStore.load() ?? ""
            guard generation == passwordLoadGeneration, !Task.isCancelled else { return }
            connectionSetup.password = password
        } catch is CancellationError {
            guard generation == passwordLoadGeneration else { return }
            connectionSetup.password = ""
        } catch {
            guard generation == passwordLoadGeneration, !Task.isCancelled else { return }
            connectionSetup.password = ""
            connectionSetup.phase = .failed(error.localizedDescription)
        }
        if generation == passwordLoadGeneration { passwordLoadTask = nil }
    }

    func saveWiFiPassword() async {
        do { try await passwordStore.save(connectionSetup.password) }
        catch { connectionSetup.phase = .failed(error.localizedDescription) }
    }

    func deleteSavedWiFiPassword() async {
        do {
            try await passwordStore.delete()
            connectionSetup.password = ""
        } catch {
            connectionSetup.phase = .failed(error.localizedDescription)
        }
    }

    func startManualConnectionVerification() {
        supersedeAutomaticRecovery()
        connectionSetupTask?.cancel()
        connectionSetupTask = Task { [weak self] in
            await self?.verifyManualConnection()
            self?.connectionSetupTask = nil
        }
    }

    func verifyManualConnection() async {
        supersedeAutomaticRecovery()
        connectionSetup.phase = .connecting
        await connectionCoordinator.verifyCurrentNetwork()
        switch connectionCoordinator.state {
        case .ready:
            connectionSetup.phase = .verifiedSuccess
            accessibilityAnnouncer.announce(L10n.text("Connection successful"))
            await refreshDevice()
            await applyPendingSettingsAfterVerifiedReady()
            if case .connected = repository.state {
                destination = .ride
                autoStartPreviewIfAllowed()
            }
        case .retrying, .probing, .waitingForForeground:
            connectionSetup.phase = .retrying
        case let .failed(message):
            connectionSetup.phase = .failed(message)
        case .cancelled:
            connectionSetup.phase = .idle
        case .idle, .joiningWiFi:
            break
        }
    }

    func startConnectionFromSetup() {
        supersedeAutomaticRecovery()
        connectionSetupTask?.cancel()
        connectionSetupTask = Task { [weak self] in
            await self?.connectFromSetup()
            self?.connectionSetupTask = nil
        }
    }

    func connectFromSetup() async {
        supersedeAutomaticRecovery()
        let credentials = WiFiNetworkCredentials(ssid: connectionSetup.ssid, passphrase: connectionSetup.password)
        connectionSetup.phase = .connecting
        await connectionCoordinator.prepare(using: credentials)
        switch connectionCoordinator.state {
        case .ready:
            connectionSetup.password = ""
            connectionSetup.isPresented = false
            connectionSetup.phase = .idle
            await refreshDevice()
            await applyPendingSettingsAfterVerifiedReady()
            if case .connected = repository.state {
                destination = .ride
                autoStartPreviewIfAllowed()
            }
        case .retrying, .probing, .waitingForForeground:
            connectionSetup.phase = .retrying
        case let .failed(message):
            connectionSetup.phase = .failed(message)
        case .cancelled:
            connectionSetup.password = ""
            connectionSetup.phase = .idle
        case .idle, .joiningWiFi:
            break
        }
    }

    func cancelConnectionSetup() async {
        await connectionSetupDidDismiss()
    }

    func connectionSetupDidDismiss() async {
        cancelPasswordLoad()
        connectionSetupTask?.cancel()
        connectionSetupTask = nil
        await connectionCoordinator.cancel()
        await cancelPreparationForLifecycle()
        connectionSetup.password = ""
        connectionSetup.revealsPassword = false
        connectionSetup.phase = .idle
        connectionSetup.isPresented = false
    }

    func startRefresh() {
        guard preparationTask == nil else { return }
        if hasActiveDownloads {
            pendingRefreshAfterDownloads = true
            snapshotMessage = L10n.text("Download in progress. Settings refresh will run when it finishes.")
            return
        }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            await self?.refreshDevice()
            self?.refreshTask = nil
            if self?.destination == .ride {
                self?.autoStartPreviewIfAllowed()
            }
        }
    }

    func refreshDevice() async {
        if hasActiveDownloads, case .connected = repository.state {
            pendingRefreshAfterDownloads = true
            return
        }
        rideState = .connecting
        settingsPhase = .loading
        transactionMessage = nil
        remap()
        await repository.connect()
        if case .connected = repository.state {
            let clockSynced = await repository.storageReader.syncClock()
            cameraClockSyncedAt = clockSynced ? Date() : nil
            cameraClockSyncFailed = !clockSynced
            if let fallback = SafeDeviceConfigurationReader.fallbackSettings() {
                safeSettings = fallback
                settingsPhase = .loaded
                remap()
            }
            storageVerification = await repository.storageReader.read()
            storageIsCurrent = true
            if case let .accessible(files, used) = storageVerification {
                let defaults = UserDefaults.standard
                defaults.set(Int(clamping: used), forKey: Self.lastStorageBytesKey)
                defaults.set(Int(files), forKey: Self.lastStorageFileCountKey)
            }
            refreshCardSpaceWarning()
            guard !Task.isCancelled else {
                storageIsCurrent = false
                remap()
                return
            }
            do {
                let snapshot = try await configurationReader.readSafeSettings()
                liveMenu = snapshot.menu
                try await pendingSettingStore.replaceValidatedCatalog(with: snapshot.settings)
                pendingDocument = try await pendingSettingStore.load()
                safeSettings = decorate(snapshot.settings)
                settingsPhase = .loaded
            } catch is CancellationError {
                liveMenu = []
                safeSettings = pendingDocument.offlineSettings(outcomes: pendingOutcomes)
                settingsPhase = safeSettings.isEmpty ? .idle : .loaded
            } catch {
                liveMenu = []
                safeSettings = pendingDocument.offlineSettings(outcomes: pendingOutcomes)
                settingsPhase = .failed(L10n.text("Menu.xml could not be loaded from R1-Plus."))
            }
        } else {
            storageVerification = .unavailable
            remoteLibraryItems = []
            lastKnownListing = .unavailable
            libraryThumbnails = [:]
            libraryState = LibraryState.compose(local: mediaLibrary.scan(), remote: [])
            liveMenu = []
            safeSettings = pendingDocument.offlineSettings(outcomes: pendingOutcomes)
            settingsPhase = safeSettings.isEmpty ? .idle : .loaded
        }
        remap()
        await updateAutomationReadiness()
        if destination == .library { loadLibrary() }
    }

    func reloadPendingSettings() async {
        do {
            pendingDocument = try await pendingSettingStore.load()
            if liveMenu.isEmpty {
                safeSettings = pendingDocument.offlineSettings(outcomes: pendingOutcomes)
                if !safeSettings.isEmpty { settingsPhase = .loaded }
            } else {
                safeSettings = decorate(safeSettings)
            }
            remap()
        } catch {
            transactionMessage = L10n.text("Saved setting selections could not be loaded.")
            remap()
        }
    }

    func selectSetting(id: UInt32, newValue: String) async {
        do {
            try await pendingSettingStore.select(id: id, value: newValue)
            pendingDocument = try await pendingSettingStore.load()
            pendingOutcomes[id] = pendingDocument.pending.contains(where: { $0.parameterID == id }) ? .queued : nil
            safeSettings = liveMenu.isEmpty ? pendingDocument.offlineSettings(outcomes: pendingOutcomes) : decorate(safeSettings)
            transactionMessage = nil
            remap()
        } catch {
            return
        }
    }

    func removePendingSetting(id: UInt32) async {
        do {
            try await pendingSettingStore.remove(id: id)
            pendingDocument = try await pendingSettingStore.load()
            pendingOutcomes[id] = nil
            safeSettings = liveMenu.isEmpty ? pendingDocument.offlineSettings(outcomes: pendingOutcomes) : decorate(safeSettings)
            remap()
        } catch {
            transactionMessage = L10n.text("The queued selection could not be removed.")
            remap()
        }
    }

    private func applyPendingSettingsAfterVerifiedReady() async {
        guard case .connected = repository.state, !liveMenu.isEmpty else { return }
        let intents = pendingDocument.pending.sorted { $0.parameterID < $1.parameterID }
        for intent in intents {
            if Task.isCancelled {
                pendingOutcomes[intent.parameterID] = .cancelled
                break
            }
            guard let menuSetting = liveMenu.first(where: { $0.id == intent.parameterID }),
                  SettingPolicy.cameraWritableIDs.contains(intent.parameterID),
                  !menuSetting.allowedValues.isEmpty,
                  menuSetting.allowedValues.contains(intent.value) else {
                pendingOutcomes[intent.parameterID] = .stale
                continue
            }
            do {
                let confirmation = try await transactions.prepare(id: intent.parameterID, newValue: intent.value, menu: liveMenu)
                if confirmation.oldValue == intent.value {
                    try await pendingSettingStore.remove(id: intent.parameterID)
                    pendingOutcomes[intent.parameterID] = .unchanged
                    pendingDocument = try await pendingSettingStore.load()
                    continue
                }
                let result = try await transactions.apply(
                    id: intent.parameterID,
                    newValue: intent.value,
                    confirmation: confirmation,
                    menu: liveMenu
                )
                try await pendingSettingStore.remove(id: intent.parameterID)
                pendingDocument = try await pendingSettingStore.load()
                pendingOutcomes[intent.parameterID] = .applied
                if let index = safeSettings.firstIndex(where: { $0.parameterID == result.parameterID }) {
                    let current = safeSettings[index]
                    safeSettings[index] = SafeDeviceSetting(
                        parameterID: current.parameterID,
                        title: current.title,
                        value: result.verifiedValue,
                        options: current.options,
                        pendingValue: nil,
                        pendingOutcome: .applied
                    )
                }
            } catch is CancellationError {
                pendingOutcomes[intent.parameterID] = .cancelled
                break
            } catch {
                pendingOutcomes[intent.parameterID] = .failed
            }
        }
        safeSettings = decorate(safeSettings)
        transactionMessage = pendingOutcomes.values.contains(.failed) || pendingOutcomes.values.contains(.stale)
            ? L10n.text("Some queued settings still need attention.")
            : L10n.text("Queued settings were applied safely.")
        remap()
    }

    private func decorate(_ settings: [SafeDeviceSetting]) -> [SafeDeviceSetting] {
        let pendingByID = Dictionary(uniqueKeysWithValues: pendingDocument.pending.map { ($0.parameterID, $0.value) })
        return settings.map { setting in
            let pending = pendingByID[setting.parameterID]
            let outcome = pendingOutcomes[setting.parameterID] ?? (pending == nil ? setting.pendingOutcome : .queued)
            return SafeDeviceSetting(
                parameterID: setting.parameterID,
                title: setting.title,
                value: setting.value,
                options: setting.options,
                pendingValue: pending,
                pendingOutcome: outcome,
                readFailed: setting.readFailed
            )
        }
    }

    func cancelSettingChange() {}

    func confirmSettingChange() async {
        // Confirmation-based application was retired by T17. This compatibility entry point
        // intentionally performs no device I/O; queued settings apply only after verified ready.
    }

    @MainActor
    func testPreRideAudioAlert() {
        Task { [failureAnnouncer] in
            await failureAnnouncer.announce(PreRideFailureSummary(failures: [.configuration]))
        }
    }

    func prepareCamera() {
        startPreRideCheck()
    }

    func startPreRideCheck() {
        guard preparationTask == nil, !lifecycle.isInBackground else { return }
        guard !hasActiveDownloads else {
            snapshotMessage = L10n.text("Download in progress. Try again when it finishes.")
            return
        }
        let priorRefresh = refreshTask
        priorRefresh?.cancel()
        refreshTask = nil
        let priorDiagnostics = diagnosticsTask
        priorDiagnostics?.cancel()
        diagnosticsTask = nil
        preparationGeneration += 1
        let generation = preparationGeneration
        preRideCheck = .running
        destination = .ride
        remap()
        preparationTask = Task { [weak self] in
            await priorRefresh?.value
            await priorDiagnostics?.value
            guard !Task.isCancelled else { return }
            await self?.runPreRideCheck(generation: generation)
        }
    }

    private func runPreRideCheck(generation: Int) async {
        await refreshDevice()
        guard generation == preparationGeneration, !Task.isCancelled else { return }

        var failures: [PreRideFailure] = []
        if case .connected = repository.state {} else { failures.append(.connection) }
        if settingsPhase != .loaded { failures.append(.configuration) }

        let results = await diagnostics.runKnownEndpoints()
        guard generation == preparationGeneration, !Task.isCancelled else { return }
        let reachable = L10n.text("Reachable")
        if results.count != 2 || results.contains(where: { $0.result != reachable }) {
            failures.append(.localServices)
        }

        diagnosticItems = results
        preRideCheck = .completed(failures: failures)
        remap()
        guard !failures.isEmpty, generation == preparationGeneration, !Task.isCancelled else {
            preparationTask = nil
            return
        }
        await failureAnnouncer.announce(PreRideFailureSummary(failures: failures))
        guard generation == preparationGeneration else { return }
        preparationTask = nil
    }

    func handlePendingAutomation() async {
        guard let action = await CameraAutomationCommandStore.shared.consume() else { return }
        switch action {
        case .prepareCamera:
            prepareCamera()
        case .openLiveCamera:
            if case .connected = repository.state {
                destination = .ride
            } else {
                presentConnectionSetup()
            }
        }
    }

    func startPreview() {
        previewSuppressedForCurrentConnection = false
        guard !hasActiveDownloads else {
            snapshotMessage = L10n.text("Download in progress. Preview will resume when it finishes.")
            return
        }
        preview.start()
    }

    func stopPreview() {
        previewSuppressedForCurrentConnection = true
        Task { await preview.stopAndWait() }
    }

    private func autoStartPreviewIfAllowed() {
        guard destination == .ride,
              !hasActiveDownloads,
              !lifecycle.isInBackground,
              !previewSuppressedForCurrentConnection,
              preview.capability.permitsPreview,
              case .connected = repository.state else { return }
        switch preview.state {
        case .idle, .stopped:
            preview.start()
        case .starting, .live, .unavailable:
            break
        }
    }

    private func foregroundDidBecomeActive() {
        isForegroundActive = true
        networkPathObserver.start { [weak self] availability in
            Task { @MainActor in self?.networkPathChanged(availability) }
        }
        startAutomaticRecovery()
        processPendingPhotoSavesIfPossible()
        if hasActiveDownloads {
            autoStartPreviewIfAllowed()
        } else {
            updateDownloadRuntimeState()
        }
    }

    private func enqueuePhotoSave(_ url: URL) {
        guard photoSaver != nil else { return }
        pendingPhotoSaveURLs.append(url)
        processPendingPhotoSavesIfPossible()
    }

    private func processPendingPhotoSavesIfPossible() {
        guard !lifecycle.isInBackground,
              photoSaveTask == nil,
              let saver = photoSaver,
              !pendingPhotoSaveURLs.isEmpty else { return }
        let url = pendingPhotoSaveURLs.removeFirst()
        photoSaveTask = Task { [weak self] in
            let saved = await saver.saveMedia(at: url)
            guard let self else { return }
            if saved {
                self.snapshotMessage = L10n.text("Recording saved to Photos")
            } else {
                self.libraryActionMessage = L10n.text("Recording saved in Library. Allow Photos access to also save it in Photos.")
            }
            self.photoSaveTask = nil
            self.processPendingPhotoSavesIfPossible()
        }
    }

    private func backgroundDidBegin() {
        isForegroundActive = false
        networkPathObserver.cancel()
        supersedeAutomaticRecovery()
    }

    private func networkPathChanged(_ availability: NetworkPathAvailability) {
        guard isForegroundActive else { return }
        networkAvailability = availability
        restartAutomaticRecoveryForPathTrigger()
    }

    private func restartAutomaticRecoveryForPathTrigger() {
        automaticRecoveryGeneration += 1
        automaticRecoveryTask?.cancel()
        automaticRecoveryTask = nil
        connectionCoordinator.cancelCurrentOperation()
        startAutomaticRecovery()
    }

    private func startAutomaticRecovery() {
        guard isForegroundActive,
              connectionSetupTask == nil,
              automaticRecoveryTask == nil,
              automaticRecoveryPolicy.maxAttempts > 0 else { return }
        automaticRecoveryGeneration += 1
        let generation = automaticRecoveryGeneration
        automaticRecoveryTask = Task { [weak self] in
            await self?.runAutomaticRecovery(generation: generation)
        }
        remap()
    }

    private func runAutomaticRecovery(generation: Int) async {
        for attempt in 1...automaticRecoveryPolicy.maxAttempts {
            guard automaticRecoveryMayContinue(generation: generation) else {
                finishAutomaticRecovery(generation: generation)
                return
            }

            await connectionCoordinator.verifyCurrentNetworkOnce()
            guard automaticRecoveryMayContinue(generation: generation) else {
                finishAutomaticRecovery(generation: generation)
                return
            }

            if connectionCoordinator.state == .ready {
                if wasConnected {
                    autoStartPreviewIfAllowed()
                    finishAutomaticRecovery(generation: generation)
                    return
                }

                await refreshDevice()
                guard automaticRecoveryMayContinue(generation: generation) else {
                    finishAutomaticRecovery(generation: generation)
                    return
                }
                if case .connected = repository.state {
                    await applyPendingSettingsAfterVerifiedReady()
                    autoStartPreviewIfAllowed()
                    finishAutomaticRecovery(generation: generation)
                    return
                }
            }

            guard attempt < automaticRecoveryPolicy.maxAttempts else {
                confirmAutomaticRecoveryFailure(generation: generation)
                return
            }
            let delay = automaticRecoveryPolicy.delays.isEmpty
                ? .zero
                : automaticRecoveryPolicy.delays[min(attempt - 1, automaticRecoveryPolicy.delays.count - 1)]
            do { try await automaticRecoverySleep(delay) }
            catch {
                finishAutomaticRecovery(generation: generation)
                return
            }
        }
    }

    private func automaticRecoveryMayContinue(generation: Int) -> Bool {
        generation == automaticRecoveryGeneration
            && !Task.isCancelled
            && isForegroundActive
            && connectionSetupTask == nil
    }

    private func confirmAutomaticRecoveryFailure(generation: Int) {
        guard automaticRecoveryMayContinue(generation: generation) else {
            finishAutomaticRecovery(generation: generation)
            return
        }
        repository.cancel()
        storageVerification = .unavailable
        finishAutomaticRecovery(generation: generation)
    }

    private func finishAutomaticRecovery(generation: Int) {
        guard generation == automaticRecoveryGeneration else { return }
        automaticRecoveryTask = nil
        remap()
    }

    private func supersedeAutomaticRecovery() {
        automaticRecoveryGeneration += 1
        automaticRecoveryTask?.cancel()
        automaticRecoveryTask = nil
        connectionCoordinator.cancelCurrentOperation()
        remap()
    }

    func startDiagnostics() {
        guard preparationTask == nil else { return }
        guard !hasActiveDownloads else {
            snapshotMessage = L10n.text("Download in progress. Try again when it finishes.")
            return
        }
        diagnosticsTask?.cancel()
        diagnosticsTask = Task { [weak self] in
            await self?.runDiagnostics()
            self?.diagnosticsTask = nil
        }
    }

    func runDiagnostics() async {
        let results = await diagnostics.runKnownEndpoints()
        guard !Task.isCancelled else { return }
        diagnosticItems = results
        remap()
    }

    func startBluetoothProbe() {
        bluetoothProbe.start(policy: BluetoothProbePolicy(userInitiated: true, timeout: .seconds(8)))
    }

    func readBluetoothBattery(_ candidate: BluetoothDiscoveryCandidate) {
        bluetoothProbe.readBattery(for: candidate)
    }

    func cancelBluetoothProbe() { bluetoothProbe.cancel() }

    private func cancelRefreshAndConnectionForLifecycle() async {
        refreshTask?.cancel()
        refreshTask = nil
        connectionSetupTask?.cancel()
        connectionSetupTask = nil
        if hasActiveDownloads {
            cancelPasswordLoad()
            connectionSetup.password = ""
            connectionSetup.revealsPassword = false
            connectionSetup.phase = .idle
            connectionSetup.isPresented = false
            remap()
            return
        }
        let hadCameraModeWork = destination == .library || remotePlaybackPresentation != nil || remotePlaybackSession != nil || libraryTask != nil || thumbnailBatchTask != nil
        stopRemotePlayback()
        let activePlaybackTask = remotePlaybackTask
        if remotePlaybackSession != nil || activePlaybackTask != nil {
            let session = remotePlaybackSession
            await session?.stop()
            await activePlaybackTask?.value
        }
        if let thumbnailTask = thumbnailBatchTask { await thumbnailTask.value }
        if hadCameraModeWork {
            _ = await repository.storageReader.forceRecordModeAndRestartStreaming()
        }
        repository.cancel()
        remoteLibraryItems = []
        libraryState = LibraryState.compose(local: mediaLibrary.scan(), remote: [])
        storageVerification = .unavailable
        await connectionCoordinator.cancel()
        cancelPasswordLoad()
        connectionSetup.phase = .idle
        connectionSetup.isPresented = false
        remap()
    }

    private func cancelDiagnosticsForLifecycle() {
        diagnosticsTask?.cancel()
        diagnosticsTask = nil
    }

    private func cancelPreparationForLifecycle() async {
        preparationGeneration += 1
        preparationTask?.cancel()
        preparationTask = nil
        preRideCheck = .idle
        if hasActiveDownloads {
            await failureAnnouncer.cancel()
            remap()
            return
        }
        let hadCameraModeWork = destination == .library || remotePlaybackPresentation != nil || remotePlaybackSession != nil || libraryTask != nil || thumbnailBatchTask != nil
        stopRemotePlayback()
        let activePlaybackTask = remotePlaybackTask
        if remotePlaybackSession != nil || activePlaybackTask != nil {
            let session = remotePlaybackSession
            await session?.stop()
            await activePlaybackTask?.value
        }
        if let thumbnailTask = thumbnailBatchTask { await thumbnailTask.value }
        if hadCameraModeWork {
            _ = await repository.storageReader.forceRecordModeAndRestartStreaming()
        }
        repository.cancel()
        remoteLibraryItems = []
        libraryState = LibraryState.compose(local: mediaLibrary.scan(), remote: [])
        storageVerification = .unavailable
        await failureAnnouncer.cancel()
        remap()
    }

    private func clearTransientCredential() {
        cancelPasswordLoad()
        connectionSetup.password = ""
        connectionSetup.revealsPassword = false
    }

    private func cancelPasswordLoad() {
        passwordLoadGeneration += 1
        passwordLoadTask?.cancel()
        passwordLoadTask = nil
    }

    private func observeIntegrationServices() {
        repository.$state.sink { [weak self] state in
            guard let self else { return }
            switch state {
            case .disconnected, .failed:
                let shouldClearRemoteLibrary = self.wasConnected || !self.remoteLibraryItems.isEmpty
                if self.wasConnected { self.previewSuppressedForCurrentConnection = false }
                self.wasConnected = false
                self.storageVerification = .unavailable
                self.remoteLibraryItems = []
                if shouldClearRemoteLibrary {
                    self.libraryState = LibraryState.compose(local: self.mediaLibrary.scan(), remote: [])
                }
                if self.preview.state != .idle { self.preview.cancel() }
            case .connected:
                self.wasConnected = true
            case .connecting, .retrying:
                // A bounded refresh temporarily uses these phases. Keep an existing
                // preview and manual-stop suppression intact for the same connection.
                break
            }
            self.remap()
        }.store(in: &subscriptions)
        preview.$state.sink { [weak self] _ in self?.remap() }.store(in: &subscriptions)
        connectionCoordinator.$state.sink { [weak self] _ in self?.remap() }.store(in: &subscriptions)
        bluetoothProbe.$state.combineLatest(bluetoothProbe.$evidence)
            .sink { [weak self] state, evidence in self?.mapBluetooth(state: state, evidence: evidence) }
            .store(in: &subscriptions)
    }

    private func mapBluetooth(state: BluetoothCapabilityProbe.State, evidence: [BluetoothCapabilityEvidence]) {
        let probeState: BluetoothProbeUIState
        let batteryState: BluetoothBatteryState
        let candidate: BluetoothDiscoveryCandidate?
        switch state {
        case .idle:
            probeState = .notStarted; batteryState = .notAvailable; candidate = nil
        case .waitingForBluetooth:
            probeState = .waiting; batteryState = .notAvailable; candidate = nil
        case .scanning:
            probeState = .scanning; batteryState = .notAvailable; candidate = nil
        case let .compatibleServiceFound(found):
            probeState = .finished; batteryState = .compatibleServiceFound; candidate = found
        case let .readingBattery(found):
            probeState = .finished; batteryState = .reading; candidate = found
        case let .batteryPercentage(value):
            probeState = .finished; batteryState = .percentage(value); candidate = nil
        case .finished:
            probeState = .finished; batteryState = .notAvailable; candidate = nil
        case let .failed(message):
            probeState = .failed(message: message); batteryState = .failed(message); candidate = nil
        case .cancelled:
            probeState = .cancelled; batteryState = .cancelled; candidate = nil
        }
        bluetoothEvidence = BluetoothEvidence(
            verifiedProfiles: ClassicBluetoothProfile.allCases.map(\.rawValue),
            cameraControlConfirmed: false,
            explanation: L10n.text("The user-started probe reports only app-accessible service advertisements. Known Classic audio profiles remain separate and do not prove camera control."),
            probeState: probeState,
            discoveredServices: evidence.flatMap(\.serviceUUIDs).uniqued().sorted(),
            batteryState: batteryState,
            compatibleCandidate: candidate
        )
        remap()
    }

    private func remap() {
        let connection = displayedConnectionState
        rideState = AppStateMapper.ride(
            connection: connection,
            settings: safeSettings,
            preview: preview.state,
            capability: preview.capability,
            preRideCheck: preRideCheck,
            storage: storageVerification,
            cardCapacityGB: cardCapacityGB,
            storageIsCurrent: storageIsCurrent && { if case .connected = connection { return true } else { return false } }()
        )
        deviceState = AppStateMapper.device(
            connection: connection,
            settingsPhase: settingsPhase,
            settings: safeSettings,
            pendingConfirmation: nil,
            transactionMessage: transactionMessage,
            bluetooth: bluetoothEvidence,
            diagnostics: diagnosticItems
        )
        settingsState = AppStateMapper.settings(
            connection: connection,
            settings: safeSettings,
            localStorageUsage: mediaLibrary.storageUsage()
        )
    }





    private var displayedConnectionState: DeviceConnectionState {
        guard automaticRecoveryTask != nil else { return repository.state }
        switch connectionCoordinator.state {
        case let .probing(attempt): return .connecting(attempt: attempt)
        case let .retrying(nextAttempt), let .waitingForForeground(nextAttempt): return .retrying(attempt: nextAttempt)
        default: break
        }
        switch repository.state {
        case .connected:
            return repository.state
        case .disconnected, .failed:
            return .connecting(attempt: 1)
        case .connecting, .retrying:
            return repository.state
        }
    }

    private func updateAutomationReadiness() async {
        let reachable: Bool = if case .connected = repository.state { true } else { false }
        await AutomationReadinessStore.shared.update(CameraAutomationReadiness(
            wifiConfiguration: .available,
            localNetwork: reachable ? .authorized : .unknown,
            deviceReachable: reachable
        ))
    }

    static func appMediaDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("R1PlusApp/Media", isDirectory: true)
    }

}

private actor TestingWiFiJoiner: WiFiJoining {
    func join(_ credentials: WiFiNetworkCredentials) async throws {}
    func cancel() async {}
}

private struct TestingNetworkProbe: LocalNetworkProbing {
    func probe() async throws {}
}

private struct TestingDiagnostics: BoundedDiagnosticsRunning {
    func runKnownEndpoints() async -> [DeviceDiagnostic] { [] }
}

private extension Sequence where Element: Hashable {
    func uniqued() -> [Element] {
        var seen: Set<Element> = []
        return filter { seen.insert($0).inserted }
    }


}
