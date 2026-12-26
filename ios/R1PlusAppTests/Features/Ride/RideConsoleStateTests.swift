import AVFAudio
import XCTest
#if canImport(R1PlusApp)
@testable import R1PlusApp
#endif

@MainActor
final class RideConsoleStateTests: XCTestCase {
    func testReadinessSummaryCountsReadyItems() {
        let summary = ReadinessSummary(items: [
            .init(kind: .cameraLink, title: "Camera link", detail: "Stable", isReady: true),
            .init(kind: .deviceMode, title: "Device mode", detail: "1080p · WDR", isReady: true),
            .init(kind: .storage, title: "Storage", detail: "Unavailable", isReady: false),
            .init(kind: .audio, title: "Audio", detail: "Enabled", isReady: true)
        ])
        XCTAssertEqual(summary.readyCount, 3)
        XCTAssertEqual(summary.statusText, "3 of 4 ready")
        XCTAssertFalse(summary.isFullyReady)
    }

    func testPermissionFixtureDoesNotClaimDeviceRecording() {
        let state = RideConsoleState.permissionRequired
        XCTAssertEqual(state.camera.presentation, .permissionRequired)
        XCTAssertTrue(state.camera.captureDescription.localizedCaseInsensitiveContains("local"))
        XCTAssertTrue(state.prepareReminder.detail.localizedCaseInsensitiveContains("cannot confirm"))
    }

    func testAllNamedCameraPresentationsRemainDistinct() {
        let states: Set<CameraPresentation> = [.live, .connecting, .stopped, .unavailable, .permissionRequired, .offline]
        XCTAssertEqual(states.count, 6)
    }

    func testProductionStartupIsOfflineAndNothingWasChecked() {
        let state = RideConsoleState.initial

        XCTAssertEqual(state.deviceStatus, "Not connected")
        XCTAssertEqual(state.camera.presentation, .offline)
        XCTAssertEqual(state.readiness.readyCount, 0)
        XCTAssertEqual(state.readiness.items.count, 4)
        XCTAssertTrue(state.readiness.items.allSatisfy { $0.detail == "Not checked" && !$0.isReady })
    }

    func testRealConnectionAndReadOnlySettingsMapVerifiedStorageUsage() {
        let settings = [
            SafeDeviceSetting(id: "0", title: "Video resolution", value: "1080P", detail: "Read-only value from R1-Plus", isEditable: false),
            SafeDeviceSetting(id: "4", title: "Wide dynamic range", value: "On", detail: "Read-only value from R1-Plus", isEditable: false),
            SafeDeviceSetting(id: "5", title: "Recording audio", value: "On", detail: "Read-only value from R1-Plus", isEditable: false)
        ]

        let state = AppStateMapper.ride(
            connection: .connected(status: "ready"),
            settings: settings,
            preview: .unavailable(LivePreviewCapability.productionUnavailableReason),
            storage: .accessible(fileCount: 2, usedBytes: 22_972 * 1_024)
        )

        XCTAssertEqual(state.camera.presentation, .unavailable)
        XCTAssertFalse(state.camera.canCaptureLocally)
        XCTAssertEqual(state.readiness.items.first(where: { $0.kind == .cameraLink })?.isReady, true)
        XCTAssertEqual(state.readiness.items.first(where: { $0.kind == .deviceMode })?.detail, "1080P · WDR On")
        XCTAssertEqual(state.readiness.items.first(where: { $0.kind == .storage })?.detail, AppStateMapper.storageDetail(fileCount: 2, usedBytes: 22_972 * 1_024, locale: .current))
        XCTAssertEqual(state.readiness.items.first(where: { $0.kind == .storage })?.isReady, true)
        XCTAssertEqual(state.readiness.items.first(where: { $0.kind == .audio })?.detail, "On")
    }

    func testProductionPreviewMapsLiveJPEGFrame() {
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        let state = AppStateMapper.ride(
            connection: .connected(status: "ready"),
            settings: [],
            preview: .live(jpegData: jpeg, width: 480, height: 272),
            capability: .production
        )

        XCTAssertEqual(state.camera.presentation, .live)
        XCTAssertEqual(state.camera.frameJPEG, jpeg)
        XCTAssertTrue(state.camera.canCaptureLocally)
        XCTAssertTrue(state.camera.detail.contains("480×272"))
        XCTAssertTrue(state.camera.detail.contains("RTSP/RTP MJPEG"))
    }

    func testUnavailablePreviewModelCancellationReturnsToIdleWithoutStartingTransport() {
        let model = LivePreviewModel(capability: .unavailable, session: nil)
        model.start()
        XCTAssertEqual(model.state, .unavailable(LivePreviewCapability.productionUnavailableReason))

        model.cancel()

        XCTAssertEqual(model.state, .idle)
    }

    func testPreRideAssetSelectorExhaustivelyMapsEveryCombinationForSpanishAndEnglish() {
        let combinations: [([PreRideFailure], String)] = [
            ([.connection], "connection"),
            ([.configuration], "configuration"),
            ([.localServices], "local-services"),
            ([.connection, .configuration], "connection-configuration"),
            ([.connection, .localServices], "connection-local-services"),
            ([.configuration, .localServices], "configuration-local-services"),
            ([.connection, .configuration, .localServices], "all")
        ]

        for (locale, language) in [(Locale(identifier: "es-CL"), "es"), (Locale(identifier: "en-US"), "en")] {
            for (failures, basename) in combinations {
                XCTAssertEqual(
                    PreRideAudioAssetSelector.asset(for: locale, summary: .init(failures: failures)),
                    PreRideAudioAsset(subdirectory: "PreRideAudio/\(language)", basename: basename, extension: "wav")
                )
            }
        }
    }

    func testPreRideAssetSelectorUsesCanonicalOrderDeduplicationAndSpanishBaseLanguage() {
        let summary = PreRideFailureSummary(failures: [.localServices, .connection, .connection])

        XCTAssertEqual(summary.failures, [.connection, .localServices])
        XCTAssertEqual(
            PreRideAudioAssetSelector.asset(for: Locale(identifier: "es_419"), summary: summary),
            PreRideAudioAsset(subdirectory: "PreRideAudio/es", basename: "connection-local-services", extension: "wav")
        )
    }

    func testPreRideAssetSelectorReturnsNothingForEmptySummaryAndNeverUsesRuntimeTextInPath() {
        XCTAssertNil(PreRideAudioAssetSelector.asset(for: Locale(identifier: "es"), summary: .init(failures: [])))

        let assets = PreRideFailure.allCases.compactMap {
            PreRideAudioAssetSelector.asset(for: Locale(identifier: "fr-FR"), summary: .init(failures: [$0]))
        }
        XCTAssertEqual(Set(assets.map(\.subdirectory)), ["PreRideAudio/en"])
        XCTAssertEqual(Set(assets.map(\.extension)), ["wav"])
        XCTAssertEqual(Set(assets.map(\.basename)), ["connection", "configuration", "local-services"])
        XCTAssertFalse(assets.contains { $0.bundlePath.contains(PreRideFailureSummary(failures: [.connection]).localizedText) })
    }

    func testFailureSummaryUsesOriginalCanonicalCategoriesAndSanitizedText() {
        let summary = PreRideFailureSummary(failures: [.localServices, .connection, .connection])

        XCTAssertEqual(PreRideFailure.allCases, [.connection, .configuration, .localServices])
        XCTAssertEqual(summary.failures, [.connection, .localServices])
        XCTAssertEqual(
            summary.localizedText(locale: Locale(identifier: "es")),
            "La comprobación antes de salir encontró un problema con: la conexión de la cámara, los servicios locales de la cámara."
        )
        XCTAssertEqual(
            summary.localizedText(locale: Locale(identifier: "en")),
            "Pre-ride check found a problem with: camera connection, local camera services."
        )
    }

    func testBundledAudioPolicyRemainsOutputOnlyWithoutHFPMicOrForcedRouteOptions() {
        let policy = PreRideSpeechAudioPolicy.production

        XCTAssertEqual(policy.category, .playback)
        XCTAssertEqual(policy.mode, .spokenAudio)
        XCTAssertEqual(policy.options, [])
        XCTAssertFalse(policy.options.contains(.allowBluetoothHFP))
        XCTAssertFalse(policy.options.contains(.defaultToSpeaker))
    }

    func testMissingCorruptSessionAndPlaybackStartFailuresUseOnlySanitizedFallback() async {
        for failure in PlaybackSetupFailure.allCases {
            let harness = PlaybackHarness(failure: failure)
            let announcer = harness.makeAnnouncer()

            await announcer.announce(.init(failures: [.connection]))

            let warningCount = await harness.fallback.count()
            XCTAssertEqual(warningCount, 1, "Expected fallback for \(failure)")
            XCTAssertEqual(harness.factory.createdPlayers.count, failure == .cannotStart ? 1 : 0)
        }
    }

    func testEmptySummaryDoesNotResolveActivatePlayOrFallback() async {
        let harness = PlaybackHarness()
        let announcer = harness.makeAnnouncer()

        await announcer.announce(.init(failures: []))

        XCTAssertTrue(harness.locator.lookups.isEmpty)
        XCTAssertTrue(harness.session.events.isEmpty)
        XCTAssertTrue(harness.factory.createdPlayers.isEmpty)
        let warningCount = await harness.fallback.count()
        XCTAssertEqual(warningCount, 0)
    }

    func testPlaybackCompletionResumesOnceAndDeactivatesWithNotifyOthers() async {
        let harness = PlaybackHarness()
        let announcer = harness.makeAnnouncer()
        let completion = CompletionCounter()
        let task = Task {
            await announcer.announce(.init(failures: [.connection]))
            await completion.increment()
        }
        await waitForPlayerCount(1, factory: harness.factory)

        let player = harness.factory.createdPlayers[0]
        player.complete()
        player.complete()
        await task.value

        let completionCount = await completion.value()
        let warningCount = await harness.fallback.count()
        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(player.stopCount, 0)
        XCTAssertEqual(harness.session.events, [.category, .activate, .deactivateNotifyOthers])
        XCTAssertEqual(warningCount, 0)
    }

    func testCancellationStopsResumesOnceAndIgnoresStaleCompletion() async {
        let harness = PlaybackHarness()
        let announcer = harness.makeAnnouncer()
        let completion = CompletionCounter()
        let task = Task {
            await announcer.announce(.init(failures: [.configuration]))
            await completion.increment()
        }
        await waitForPlayerCount(1, factory: harness.factory)
        let player = harness.factory.createdPlayers[0]

        task.cancel()
        await task.value
        player.complete()
        await Task.yield()

        let completionCount = await completion.value()
        XCTAssertEqual(completionCount, 1)
        XCTAssertEqual(player.stopCount, 1)
        XCTAssertEqual(harness.session.events, [.category, .activate, .deactivateNotifyOthers])
    }

    func testRepeatedAnnouncementCancelsPriorPlaybackAndStaleDelegateCannotCompleteNewerPlayback() async {
        let harness = PlaybackHarness()
        let announcer = harness.makeAnnouncer()
        let completion = CompletionCounter()
        let first = Task {
            await announcer.announce(.init(failures: [.connection]))
            await completion.increment()
        }
        await waitForPlayerCount(1, factory: harness.factory)
        let oldPlayer = harness.factory.createdPlayers[0]

        let second = Task {
            await announcer.announce(.init(failures: [.localServices]))
            await completion.increment()
        }
        await waitForPlayerCount(2, factory: harness.factory)
        let newPlayer = harness.factory.createdPlayers[1]
        await first.value

        oldPlayer.complete()
        await Task.yield()
        let countAfterStaleCompletion = await completion.value()
        XCTAssertEqual(countAfterStaleCompletion, 1)

        newPlayer.complete()
        await second.value
        let finalCompletionCount = await completion.value()
        XCTAssertEqual(finalCompletionCount, 2)
        XCTAssertEqual(oldPlayer.stopCount, 1)
        XCTAssertEqual(newPlayer.stopCount, 0)
        XCTAssertEqual(harness.session.events, [
            .category, .activate, .deactivateNotifyOthers,
            .category, .activate, .deactivateNotifyOthers
        ])
    }

    private func waitForPlayerCount(_ count: Int, factory: FakePreRideAudioPlayerFactory) async {
        for _ in 0..<100 where factory.createdPlayers.count < count {
            await Task.yield()
        }
        XCTAssertEqual(factory.createdPlayers.count, count)
    }
}

private enum PlaybackSetupFailure: CaseIterable {
    case missingAsset
    case corruptAsset
    case session
    case cannotStart
}

private final class PlaybackHarness {
    let locator: FakePreRideAudioAssetLocator
    let session: FakePreRideAudioSession
    let factory: FakePreRideAudioPlayerFactory
    let fallback = RecordingPreRideWarningFallback()

    init(failure: PlaybackSetupFailure? = nil) {
        locator = FakePreRideAudioAssetLocator(url: failure == .missingAsset ? nil : URL(fileURLWithPath: "/fixture.wav"))
        session = FakePreRideAudioSession(shouldFail: failure == .session)
        factory = FakePreRideAudioPlayerFactory(shouldThrow: failure == .corruptAsset, canStart: failure != .cannotStart)
    }

    func makeAnnouncer() -> AVSpeechPreRideFailureAnnouncer {
        AVSpeechPreRideFailureAnnouncer(
            locale: { Locale(identifier: "es") },
            assetLocator: locator,
            audioSession: session,
            playerFactory: factory,
            warningFallback: fallback
        )
    }
}

private final class FakePreRideAudioAssetLocator: PreRideAudioAssetLocating, @unchecked Sendable {
    private let url: URL?
    private(set) var lookups: [PreRideAudioAsset] = []

    init(url: URL?) { self.url = url }

    func url(for asset: PreRideAudioAsset) -> URL? {
        lookups.append(asset)
        return url
    }
}

private enum FakeSessionEvent: Equatable {
    case category
    case activate
    case deactivateNotifyOthers
}

private final class FakePreRideAudioSession: PreRideAudioSessionControlling, @unchecked Sendable {
    private let shouldFail: Bool
    private(set) var events: [FakeSessionEvent] = []

    init(shouldFail: Bool) { self.shouldFail = shouldFail }

    func configure(_ policy: PreRideSpeechAudioPolicy) throws {
        events.append(.category)
        if shouldFail { throw FakeAudioError.expected }
    }

    func activate() throws { events.append(.activate) }

    func deactivate(options: AVAudioSession.SetActiveOptions) {
        XCTAssertEqual(options, AVAudioSession.SetActiveOptions.notifyOthersOnDeactivation)
        events.append(.deactivateNotifyOthers)
    }
}

private final class FakePreRideAudioPlayerFactory: PreRideAudioPlayerCreating, @unchecked Sendable {
    private let shouldThrow: Bool
    private let canStart: Bool
    private(set) var createdPlayers: [FakePreRideAudioPlayer] = []

    init(shouldThrow: Bool, canStart: Bool) {
        self.shouldThrow = shouldThrow
        self.canStart = canStart
    }

    func makePlayer(url: URL, eventHandler: @escaping @Sendable (PreRideAudioPlaybackEvent) -> Void) throws -> any PreRideAudioPlaying {
        if shouldThrow { throw FakeAudioError.expected }
        let player = FakePreRideAudioPlayer(canStart: canStart, eventHandler: eventHandler)
        createdPlayers.append(player)
        return player
    }
}

private final class FakePreRideAudioPlayer: PreRideAudioPlaying, @unchecked Sendable {
    private let canStart: Bool
    private let eventHandler: @Sendable (PreRideAudioPlaybackEvent) -> Void
    private(set) var stopCount = 0

    init(canStart: Bool, eventHandler: @escaping @Sendable (PreRideAudioPlaybackEvent) -> Void) {
        self.canStart = canStart
        self.eventHandler = eventHandler
    }

    func play() -> Bool { canStart }
    func stop() { stopCount += 1 }
    func complete() { eventHandler(.finished) }
}

private actor RecordingPreRideWarningFallback: PreRideWarningFallingBack {
    private var warnings = 0
    func warn() { warnings += 1 }
    func count() -> Int { warnings }
}

private actor CompletionCounter {
    private var count = 0
    func increment() { count += 1 }
    func value() -> Int { count }
}

private enum FakeAudioError: Error {
    case expected
}
