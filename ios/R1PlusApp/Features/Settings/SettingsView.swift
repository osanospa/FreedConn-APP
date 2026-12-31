import SwiftUI

struct SettingsView: View {
    let state: SettingsState
    let deviceState: DeviceUIState
    let setUpConnection: () -> Void
    let selectSetting: (UInt32, String) -> Void
    let testAudioAlert: () -> Void
    let exportSanitizedReport: () -> Void
    let showLocalStorage: () -> Void
    var cardCapacityGB: Int = CardCapacityStore.defaultGB
    var selectCardCapacity: ((Int) -> Void)? = nil
    var generateTimeConfig: (() -> URL?)? = nil
    var cameraClockSyncedAt: Date? = nil
    var cameraClockSyncFailed: Bool = false
    var syncCameraClock: (() -> Void)? = nil

    @State private var activeSheet: SettingsSheet?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Tools")
                            .font(.title2.bold())
                        Text("Connection, settings, and automation")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                }
                .listRowBackground(Color.clear)

                Section {
                    SettingsPrimaryRow(
                        title: "Connection",
                        subtitle: "Set up and verify",
                        value: "Freedconn"
                    ) { setUpConnection() }
                    SettingsPrimaryRow(
                        title: "Configuration",
                        subtitle: "Apply when connected",
                        value: pendingValue
                    ) { activeSheet = .configuration }
                    SettingsPrimaryRow(
                        title: "Audio alert",
                        subtitle: "Output selected by iOS",
                        value: L10n.text("Test")
                    ) { testAudioAlert() }
                    SettingsPrimaryRow(
                        title: "Automation",
                        subtitle: "Prepare My Camera",
                        value: L10n.text("Shortcuts")
                    ) { activeSheet = .automation }
                    SettingsPrimaryRow(
                        title: "Export report",
                        subtitle: "Sanitized status and diagnostics",
                        value: L10n.text("Share")
                    ) { exportSanitizedReport() }
                    SettingsPrimaryRow(
                        title: "Local storage",
                        subtitle: "Captures from this app",
                        value: state.localStorageUsage.formatted()
                    ) { showLocalStorage() }
                }

                Section {
                    Text("Password in local Keychain. No Bluetooth camera control or unverified recording.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .listRowBackground(Color.clear)
            }
            .navigationTitle("More")
            .navigationBarTitleDisplayMode(.large)
            .listStyle(.insetGrouped)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .tint(R1Design.accent)
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .configuration:
                reusableDeviceView.configurationSheet
                    .tint(R1Design.accent)
            case .automation:
                AutomationGuidanceSheet(state: state)
                    .tint(R1Design.accent)
            }
        }
    }

    private var pendingValue: String {
        L10n.format("%d pending", state.pendingSettingsCount)
    }

    private var reusableDeviceView: DeviceView {
        DeviceView(
            state: deviceState,
            refresh: {},
            selectSetting: selectSetting,
            confirmSettingChange: {},
            cancelSettingChange: {},
            runDiagnostics: {},
            startBluetoothProbe: {},
            readBluetoothBattery: { _ in },
            cancelBluetoothProbe: {},
            cardCapacityGB: cardCapacityGB,
            selectCardCapacity: selectCardCapacity,
            generateTimeConfig: generateTimeConfig,
            cameraClockSyncedAt: cameraClockSyncedAt,
            cameraClockSyncFailed: cameraClockSyncFailed,
            syncCameraClock: syncCameraClock
        )
    }
}

private enum SettingsSheet: String, Identifiable {
    case configuration
    case automation
    var id: String { rawValue }
}

private struct SettingsPrimaryRow: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let value: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text("\(value) ·")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(minHeight: 44)
    }
}

private struct AutomationGuidanceSheet: View {
    let state: SettingsState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Assisted automation") {
                    Label {
                        Text("In Shortcuts, create a Bluetooth personal automation for R1-Plus and run Prepare My Camera immediately. The automation opens this app; camera power and recording still require the physical controls.")
                            .fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "bolt.horizontal.circle").foregroundStyle(R1Design.accent)
                    }
                    Text("Wi-Fi preparation runs only in the foreground. The app routes to Ride after R1-Plus is verified reachable.")
                        .foregroundStyle(.secondary)
                }
                Section("Connection") {
                    Text(state.connectivityExplanation)
                    Text(state.internetContinuityExplanation)
                    Text(state.connectivityAssistLimitations)
                }
                Section("Privacy") {
                    Text(state.privacyExplanation)
                }
                Section("About") {
                    LabeledContent("App", value: "R1-Plus Ride Console")
                    LabeledContent("Version", value: state.version)
                    LabeledContent("Compatibility", value: "iOS 17 or later")
                }
            }
            .navigationTitle("Automation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDragIndicator(.visible)
    }
}

struct MoreDetailSheet: View {
    let sheet: MoreSheet
    let refreshLocalStorage: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                switch sheet {
                case let .sanitizedReport(report):
                    ScrollView {
                        Text(report)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding()
                    }
                    .safeAreaInset(edge: .bottom) {
                        ShareLink(item: report) {
                            Label("Share report", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .padding()
                        .background(.bar)
                    }
                    .navigationTitle("Sanitized report")
                    .navigationBarTitleDisplayMode(.inline)
                case let .localStorage(usage):
                    List {
                        Section("App media") {
                            LabeledContent("Local media", value: usage.formatted())
                            Button(action: refreshLocalStorage) {
                                Label("Refresh", systemImage: "arrow.clockwise")
                            }
                            .frame(minHeight: 44)
                        }
                        Section {
                            Text("Counts only regular media files in this app's private media folder. It does not follow links, delete files, or access the R1-Plus microSD.")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .navigationTitle("Local storage")
                    .navigationBarTitleDisplayMode(.inline)
                    .listStyle(.insetGrouped)
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .tint(R1Design.accent)
    }
}

#Preview {
    SettingsView(
        state: .initial,
        deviceState: .initial,
        setUpConnection: {},
        selectSetting: { _, _ in },
        testAudioAlert: {},
        exportSanitizedReport: {},
        showLocalStorage: {}
    )
}
