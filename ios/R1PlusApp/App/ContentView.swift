import SwiftUI

enum PrimaryTab: CaseIterable, Sendable {
    case ride, library, device, more

    var titleKey: String {
        switch self {
        case .ride: "Ride"
        case .library: "Library"
        case .device: "Device"
        case .more: "More"
        }
    }

    var systemImage: String {
        switch self {
        case .ride: "road.lanes"
        case .library: "rectangle.stack.fill"
        case .device: "camera.fill"
        case .more: "ellipsis.circle.fill"
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: AppModel
    @State private var showAppleMusicPlayer = false

    var body: some View {
        TabView(selection: $model.destination) {
            RideConsoleView(
                state: model.rideState,
                setUpConnection: model.presentConnectionSetup,
                startPreview: model.startPreview,
                stopPreview: model.stopPreview,
                prepareCamera: model.prepareCamera,
                openPlayer: { showAppleMusicPlayer = true }
            )
            .tabItem { Label(LocalizedStringKey(PrimaryTab.ride.titleKey), systemImage: PrimaryTab.ride.systemImage) }
            .tag(AppDestination.ride)

            LibraryView(
                state: model.libraryState,
                retry: model.retryLibrary,
                downloadStates: model.libraryDownloads,
                startDownload: model.startIntercomDownload,
                cancelDownload: model.cancelIntercomDownload,
                remoteThumbnails: model.libraryThumbnails,
                requestThumbnail: model.requestIntercomThumbnail,
                playRemote: model.startRemotePlayback,
                isUpdating: model.isLibraryLoading,
                deleteRemote: model.deleteIntercomItem,
                deletingIDs: model.libraryDeleting,
                deleteAllRemote: model.deleteAllIntercomItems,
                isDeletingAll: model.isDeletingAll,
                formatRemoteCard: model.formatIntercomCard,
                isFormattingCard: model.isFormattingCard,
                canFormatCard: model.deviceState.connection == .connected,
                deleteLocal: model.deleteLocalItem
            )
                .tabItem { Label(LocalizedStringKey(PrimaryTab.library.titleKey), systemImage: PrimaryTab.library.systemImage) }
                .tag(AppDestination.library)

            DeviceView(
                state: model.deviceState,
                refresh: model.startRefresh,
                selectSetting: { id, value in Task { await model.selectSetting(id: id, newValue: value) } },
                confirmSettingChange: { Task { await model.confirmSettingChange() } },
                cancelSettingChange: model.cancelSettingChange,
                runDiagnostics: model.startDiagnostics,
                startBluetoothProbe: model.startBluetoothProbe,
                readBluetoothBattery: model.readBluetoothBattery,
                cancelBluetoothProbe: model.cancelBluetoothProbe,
                cardCapacityGB: model.cardCapacityGB,
                selectCardCapacity: model.setCardCapacity,
                generateTimeConfig: model.makeUserConfigFile,
                cameraClockSyncedAt: model.cameraClockSyncedAt,
                cameraClockSyncFailed: model.cameraClockSyncFailed,
                syncCameraClock: model.syncCameraClockNow
            )
            .tabItem { Label(LocalizedStringKey(PrimaryTab.device.titleKey), systemImage: PrimaryTab.device.systemImage) }
            .tag(AppDestination.device)


            SettingsView(
                state: model.settingsState,
                deviceState: model.deviceState,
                setUpConnection: model.presentConnectionSetup,
                selectSetting: { id, value in Task { await model.selectSetting(id: id, newValue: value) } },
                testAudioAlert: model.testPreRideAudioAlert,
                exportSanitizedReport: model.presentSanitizedReport,
                showLocalStorage: model.presentLocalStorage,
                cardCapacityGB: model.cardCapacityGB,
                selectCardCapacity: model.setCardCapacity,
                generateTimeConfig: model.makeUserConfigFile,
                cameraClockSyncedAt: model.cameraClockSyncedAt,
                cameraClockSyncFailed: model.cameraClockSyncFailed,
                syncCameraClock: model.syncCameraClockNow
            )
                .tabItem { Label(LocalizedStringKey(PrimaryTab.more.titleKey), systemImage: PrimaryTab.more.systemImage) }
                .tag(AppDestination.more)
        }
        .tint(R1Design.accent)
        .fullScreenCover(isPresented: $showAppleMusicPlayer) {
            AppleMusicPlayerView()
        }
        .sheet(isPresented: $model.connectionSetup.isPresented) {
            ConnectionSetupSheet(model: model)
        }
        .fullScreenCover(item: Binding(
            get: { model.remotePlaybackPresentation },
            set: { if $0 == nil { model.stopRemotePlayback() } }
        )) { _ in
            RemotePlaybackView(model: model)
        }
        .alert("microSD almost full", isPresented: $model.cardSpaceAlertPresented) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(model.cardSpaceWarningMessage)
        }
        .alert(model.formatAlertMessage ?? "", isPresented: Binding(
            get: { model.formatAlertMessage != nil },
            set: { if !$0 { model.formatAlertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { model.formatAlertMessage = nil }
        }
        .overlay(alignment: .top) {
            if let message = model.transientMessage {
                Text(message)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.82), in: Capsule())
                    .padding(.top, 8)
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(3))
                        if model.transientMessage == message { model.clearTransientMessage() }
                    }
                    .onTapGesture { model.clearTransientMessage() }
            }
        }
        .sheet(item: $model.moreSheet) { sheet in
            MoreDetailSheet(sheet: sheet, refreshLocalStorage: model.refreshLocalStorage)
                .tint(R1Design.accent)
                .presentationDragIndicator(.visible)
        }
        .task {
            model.loadLibrary()
            await model.handlePendingAutomation()
        }
        .onReceive(NotificationCenter.default.publisher(for: CameraAutomationCommandStore.commandEnqueued)) { _ in
            Task { await model.handlePendingAutomation() }
        }
    }
}

#Preview("App") { ContentView(model: .live()) }
