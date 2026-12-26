import AVFAudio
import Foundation
import UIKit

enum CameraPresentation: String, CaseIterable, Hashable, Sendable {
    case live, connecting, stopped, unavailable, permissionRequired, offline
}

struct CameraHeroState: Equatable, Sendable {
    let presentation: CameraPresentation
    let title: String
    let detail: String
    let captureDescription: String
    let canCaptureLocally: Bool
    let frameJPEG: Data?

    init(presentation: CameraPresentation, title: String, detail: String, captureDescription: String, canCaptureLocally: Bool, frameJPEG: Data? = nil) {
        self.presentation = presentation
        self.title = title
        self.detail = detail
        self.captureDescription = captureDescription
        self.canCaptureLocally = canCaptureLocally
        self.frameJPEG = frameJPEG
    }

    static var live: CameraHeroState {
        CameraHeroState(
            presentation: .unavailable,
            title: L10n.text("Live preview unavailable"),
            detail: L10n.text("Live preview is unavailable because RFC 2435 JPEG reconstruction is not yet validated for this device."),
            captureDescription: L10n.text("Local snapshot and recording controls stay disabled."),
            canCaptureLocally: false
        )
    }
}

enum ReadinessKind: String, Sendable { case cameraLink, deviceMode, storage, audio }

struct ReadinessItem: Identifiable, Equatable, Sendable {
    let kind: ReadinessKind
    let title: String
    let detail: String
    let isReady: Bool
    var id: String { kind.rawValue }
}

struct ReadinessSummary: Equatable, Sendable {
    let items: [ReadinessItem]
    var readyCount: Int { items.filter(\.isReady).count }
    var isFullyReady: Bool { !items.isEmpty && readyCount == items.count }
    var statusText: String { L10n.readiness(ready: readyCount, total: items.count) }
    var compactStatusText: String { L10n.format("%1$d / %2$d", readyCount, items.count) }
}

struct PrepareReminderState: Equatable, Sendable {
    let title: String
    let detail: String
    let actionTitle: String
}

struct RideConsoleState: Equatable, Sendable {
    let deviceName: String
    let deviceStatus: String
    let camera: CameraHeroState
    let readiness: ReadinessSummary
    let prepareReminder: PrepareReminderState
    let preRideCheck: PreRideCheckState

    static var initial: RideConsoleState {
        unchecked(
            camera: CameraHeroState(
                presentation: .offline,
                title: L10n.text("R1-Plus not connected"),
                detail: L10n.text("Set up the camera Wi-Fi, then check the device."),
                captureDescription: L10n.text("Local snapshots are unavailable while offline."),
                canCaptureLocally: false
            ),
            status: L10n.text("Not connected")
        )
    }

    static var connecting: RideConsoleState {
        unchecked(camera: CameraHeroState(presentation: .connecting, title: L10n.text("Connecting to camera"), detail: L10n.text("Checking the local Wi-Fi link…"), captureDescription: L10n.text("Local snapshots will be available after a real preview frame arrives."), canCaptureLocally: false), status: L10n.text("Connecting"))
    }

    static var unavailable: RideConsoleState {
        unchecked(camera: CameraHeroState(presentation: .unavailable, title: L10n.text("Camera unavailable"), detail: L10n.text("The preview did not respond."), captureDescription: L10n.text("No local snapshot is available while the camera link is unavailable."), canCaptureLocally: false), status: L10n.text("Camera unavailable"))
    }

    static var permissionRequired: RideConsoleState {
        unchecked(camera: CameraHeroState(presentation: .permissionRequired, title: L10n.text("Local network access needed"), detail: L10n.text("Allow access in Settings to reach the camera on its local network."), captureDescription: L10n.text("Local snapshots require local network permission."), canCaptureLocally: false), status: L10n.text("Permission needed"))
    }

    static var offline: RideConsoleState { initial }

    private static func unchecked(camera: CameraHeroState, status: String) -> RideConsoleState {
        let unchecked = L10n.text("Not checked")
        return RideConsoleState(
            deviceName: "R1-Plus",
            deviceStatus: status,
            camera: camera,
            readiness: ReadinessSummary(items: [
                .init(kind: .cameraLink, title: L10n.text("Camera"), detail: unchecked, isReady: false),
                .init(kind: .deviceMode, title: L10n.text("Mode"), detail: unchecked, isReady: false),
                .init(kind: .storage, title: L10n.text("microSD"), detail: unchecked, isReady: false),
                .init(kind: .audio, title: L10n.text("Audio"), detail: unchecked, isReady: false)
            ]),
            prepareReminder: .truthful,
            preRideCheck: .idle
        )
    }
}

extension PrepareReminderState {
    static var truthful: PrepareReminderState {
        PrepareReminderState(
            title: L10n.text("Check Before You Ride"),
            detail: L10n.text("Tap to run automatic foreground readiness checks. The app cannot confirm device recording. If a problem is found, it can announce a short summary over the current iPhone audio route, which may be a connected intercom."),
            actionTitle: L10n.text("Run readiness check")
        )
    }
}

/// Closed, sanitized failure categories. No device-supplied value can enter speech.
enum PreRideFailure: String, CaseIterable, Hashable, Sendable {
    case connection
    case configuration
    case localServices

    func localizedName(locale: Locale = .current) -> String {
        switch self {
        case .connection: L10n.text("camera connection", locale: locale)
        case .configuration: L10n.text("camera configuration", locale: locale)
        case .localServices: L10n.text("local camera services", locale: locale)
        }
    }

    var localizedName: String { localizedName() }
}

struct PreRideFailureSummary: Equatable, Sendable {
    let failures: [PreRideFailure]

    init(failures: [PreRideFailure]) {
        let requested = Set(failures)
        self.failures = PreRideFailure.allCases.filter(requested.contains)
    }

    var localizedText: String { localizedText() }

    func localizedText(locale: Locale = .current) -> String {
        L10n.format(
            "Pre-ride check found a problem with: %@.",
            failures.map { $0.localizedName(locale: locale) }.joined(separator: ", "),
            locale: locale
        )
    }
}

enum PreRideCheckState: Equatable, Sendable {
    case idle
    case running
    case completed(failures: [PreRideFailure])

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    var accessibilityValue: String {
        switch self {
        case .idle: L10n.text("Not started")
        case .running: L10n.text("Readiness check running")
        case .completed([]): L10n.text("Readiness check completed without detected problems")
        case let .completed(failures):
            L10n.format("Readiness check completed with problems: %@.", failures.map(\.localizedName).joined(separator: ", "))
        }
    }
}

protocol PreRideFailureAnnouncing: Sendable {
    func announce(_ summary: PreRideFailureSummary) async
    func cancel() async
}

struct PreRideSpeechAudioPolicy: Equatable, Sendable {
    let category: AVAudioSession.Category
    let mode: AVAudioSession.Mode
    let options: AVAudioSession.CategoryOptions

    static let production = PreRideSpeechAudioPolicy(
        category: .playback,
        mode: .spokenAudio,
        options: []
    )
}

struct PreRideAudioAsset: Equatable, Hashable, Sendable {
    let subdirectory: String
    let basename: String
    let `extension`: String

    var bundlePath: String { "\(subdirectory)/\(basename).\(`extension`)" }
}

enum PreRideAudioAssetSelector {
    static func asset(for locale: Locale, summary: PreRideFailureSummary) -> PreRideAudioAsset? {
        let basename: String
        switch summary.failures {
        case []: return nil
        case [.connection]: basename = "connection"
        case [.configuration]: basename = "configuration"
        case [.localServices]: basename = "local-services"
        case [.connection, .configuration]: basename = "connection-configuration"
        case [.connection, .localServices]: basename = "connection-local-services"
        case [.configuration, .localServices]: basename = "configuration-local-services"
        case [.connection, .configuration, .localServices]: basename = "all"
        default: preconditionFailure("PreRideFailureSummary must be canonical")
        }
        return asset(for: locale, basename: basename)
    }


    private static func asset(for locale: Locale, basename: String) -> PreRideAudioAsset {
        let language = locale.language.languageCode?.identifier == "es" ? "es" : "en"
        return PreRideAudioAsset(
            subdirectory: "PreRideAudio/\(language)",
            basename: basename,
            extension: "wav"
        )
    }
}

protocol PreRideAudioAssetLocating: Sendable {
    func url(for asset: PreRideAudioAsset) -> URL?
}

struct BundlePreRideAudioAssetLocator: PreRideAudioAssetLocating {
    let bundle: Bundle

    init(bundle: Bundle = .main) { self.bundle = bundle }

    func url(for asset: PreRideAudioAsset) -> URL? {
        bundle.url(
            forResource: asset.basename,
            withExtension: asset.extension,
            subdirectory: asset.subdirectory
        )
    }
}

protocol PreRideAudioSessionControlling: Sendable {
    func configure(_ policy: PreRideSpeechAudioPolicy) throws
    func activate() throws
    func deactivate(options: AVAudioSession.SetActiveOptions)
}

struct SystemPreRideAudioSession: PreRideAudioSessionControlling {
    private let session = AVAudioSession.sharedInstance()

    func configure(_ policy: PreRideSpeechAudioPolicy) throws {
        try session.setCategory(policy.category, mode: policy.mode, options: policy.options)
    }

    func activate() throws { try session.setActive(true) }

    func deactivate(options: AVAudioSession.SetActiveOptions) {
        try? session.setActive(false, options: options)
    }
}

enum PreRideAudioPlaybackEvent: Sendable {
    case finished
    case decodeError
}

protocol PreRideAudioPlaying: AnyObject, Sendable {
    func play() -> Bool
    func stop()
}

protocol PreRideAudioPlayerCreating: Sendable {
    func makePlayer(
        url: URL,
        eventHandler: @escaping @Sendable (PreRideAudioPlaybackEvent) -> Void
    ) throws -> any PreRideAudioPlaying
}

final class SystemPreRideAudioPlayer: NSObject, PreRideAudioPlaying, AVAudioPlayerDelegate, @unchecked Sendable {
    private let player: AVAudioPlayer
    private let eventHandler: @Sendable (PreRideAudioPlaybackEvent) -> Void

    init(url: URL, eventHandler: @escaping @Sendable (PreRideAudioPlaybackEvent) -> Void) throws {
        self.player = try AVAudioPlayer(contentsOf: url)
        self.eventHandler = eventHandler
        super.init()
        player.delegate = self
        player.prepareToPlay()
    }

    func play() -> Bool { player.play() }
    func stop() { player.stop() }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        eventHandler(flag ? .finished : .decodeError)
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        eventHandler(.decodeError)
    }
}

struct SystemPreRideAudioPlayerFactory: PreRideAudioPlayerCreating {
    func makePlayer(
        url: URL,
        eventHandler: @escaping @Sendable (PreRideAudioPlaybackEvent) -> Void
    ) throws -> any PreRideAudioPlaying {
        try SystemPreRideAudioPlayer(url: url, eventHandler: eventHandler)
    }
}

protocol PreRideWarningFallingBack: Sendable {
    func warn() async
}

struct SystemPreRideWarningFallback: PreRideWarningFallingBack {
    func warn() async {
        await MainActor.run {
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
        }
    }
}

actor AVSpeechPreRideFailureAnnouncer: PreRideFailureAnnouncing {
    private struct Playback {
        let id: UUID
        let player: any PreRideAudioPlaying
        let continuation: CheckedContinuation<Void, Never>
    }

    private let locale: @Sendable () -> Locale
    private let assetLocator: any PreRideAudioAssetLocating
    private let audioSession: any PreRideAudioSessionControlling
    private let playerFactory: any PreRideAudioPlayerCreating
    private let warningFallback: any PreRideWarningFallingBack
    private var playback: Playback?

    init(
        locale: @escaping @Sendable () -> Locale = { Locale.current },
        assetLocator: any PreRideAudioAssetLocating = BundlePreRideAudioAssetLocator(),
        audioSession: any PreRideAudioSessionControlling = SystemPreRideAudioSession(),
        playerFactory: any PreRideAudioPlayerCreating = SystemPreRideAudioPlayerFactory(),
        warningFallback: any PreRideWarningFallingBack = SystemPreRideWarningFallback()
    ) {
        self.locale = locale
        self.assetLocator = assetLocator
        self.audioSession = audioSession
        self.playerFactory = playerFactory
        self.warningFallback = warningFallback
    }

    func announce(_ summary: PreRideFailureSummary) async {
        guard let asset = PreRideAudioAssetSelector.asset(for: locale(), summary: summary) else { return }
        await play(asset)
    }

    private func play(_ asset: PreRideAudioAsset) async {
        cancelCurrentPlayback()
        guard let url = assetLocator.url(for: asset) else {
            await warningFallback.warn()
            return
        }

        let id = UUID()
        let player: any PreRideAudioPlaying
        do {
            let policy = PreRideSpeechAudioPolicy.production
            try audioSession.configure(policy)
            try audioSession.activate()
            player = try playerFactory.makePlayer(url: url) { [weak self] event in
                Task { await self?.received(event, for: id) }
            }
        } catch {
            audioSession.deactivate(options: .notifyOthersOnDeactivation)
            await warningFallback.warn()
            return
        }

        guard player.play() else {
            audioSession.deactivate(options: .notifyOthersOnDeactivation)
            await warningFallback.warn()
            return
        }

        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                playback = Playback(id: id, player: player, continuation: continuation)
            }
        } onCancel: {
            Task { await self.cancel(playbackID: id) }
        }
    }

    func cancel() async {
        cancelCurrentPlayback()
    }

    private func cancel(playbackID: UUID) {
        guard playback?.id == playbackID else { return }
        cancelCurrentPlayback()
    }

    private func received(_ event: PreRideAudioPlaybackEvent, for id: UUID) async {
        guard playback?.id == id else { return }
        let needsFallback: Bool
        switch event {
        case .finished: needsFallback = false
        case .decodeError: needsFallback = true
        }
        finishCurrentPlayback(stop: false)
        if needsFallback { await warningFallback.warn() }
    }

    private func cancelCurrentPlayback() {
        finishCurrentPlayback(stop: true)
    }

    private func finishCurrentPlayback(stop: Bool) {
        guard let current = playback else { return }
        playback = nil
        if stop { current.player.stop() }
        audioSession.deactivate(options: .notifyOthersOnDeactivation)
        current.continuation.resume()
    }
}
