import XCTest
@testable import R1PlusApp

@MainActor
final class AppLifecycleCoordinatorTests: XCTestCase {
    func testInactiveKeepsSystemWiFiJoinAliveWithoutStartingNewWorkOnActive() async {
        var events: [String] = []
        let coordinator = AppLifecycleCoordinator(
            cancelRefreshAndConnection: { events.append("refresh and connection") },
            cancelBluetoothProbe: { events.append("bluetooth") },
            cancelDiagnostics: { events.append("diagnostics") },
            cancelPreview: { events.append("preview") },
            clearTransientCredential: { events.append("credential") }
        )

        await coordinator.scenePhaseChanged(.inactive)
        await coordinator.scenePhaseChanged(.active)

        XCTAssertTrue(events.isEmpty)
    }

    func testBackgroundCancellationIsIdempotentUntilNextActivePeriod() async {
        var cancellationCount = 0
        let coordinator = AppLifecycleCoordinator(
            cancelRefreshAndConnection: { cancellationCount += 1 },
            cancelBluetoothProbe: {},
            cancelDiagnostics: {},
            cancelPreview: {},
            clearTransientCredential: {}
        )

        await coordinator.scenePhaseChanged(.inactive)
        await coordinator.scenePhaseChanged(.background)
        await coordinator.scenePhaseChanged(.background)
        await coordinator.scenePhaseChanged(.active)
        await coordinator.scenePhaseChanged(.background)

        XCTAssertEqual(cancellationCount, 2)
    }

    func testBackgroundAwaitsPreviewShutdownBeforeClearingCredential() async {
        var events: [String] = []
        var previewContinuation: CheckedContinuation<Void, Never>?
        let coordinator = AppLifecycleCoordinator(
            cancelRefreshAndConnection: {},
            cancelBluetoothProbe: {},
            cancelDiagnostics: {},
            cancelPreview: {
                events.append("preview began")
                await withCheckedContinuation { previewContinuation = $0 }
                events.append("preview ended")
            },
            clearTransientCredential: { events.append("credential") }
        )

        let background = Task { await coordinator.scenePhaseChanged(.background) }
        await Task.yield()
        XCTAssertEqual(events, ["preview began"])

        previewContinuation?.resume()
        await background.value
        XCTAssertEqual(events, ["preview began", "preview ended", "credential"])
    }

    func testPreparationCancellationRunsOnlyOnActualBackground() async {
        var preparationCancellations = 0
        let coordinator = AppLifecycleCoordinator(
            cancelRefreshAndConnection: {},
            cancelBluetoothProbe: {},
            cancelDiagnostics: {},
            cancelPreparation: { preparationCancellations += 1 },
            cancelPreview: {},
            clearTransientCredential: {}
        )

        await coordinator.scenePhaseChanged(.inactive)
        await coordinator.scenePhaseChanged(.active)
        XCTAssertEqual(preparationCancellations, 0)

        await coordinator.scenePhaseChanged(.background)
        XCTAssertEqual(preparationCancellations, 1)
        XCTAssertTrue(coordinator.isInBackground)
        await coordinator.scenePhaseChanged(.active)
        XCTAssertFalse(coordinator.isInBackground)
    }
}
