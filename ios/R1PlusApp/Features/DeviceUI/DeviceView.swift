import SwiftUI

struct DeviceView: View {
    let state: DeviceUIState
    let refresh: () -> Void
    let selectSetting: (UInt32, String) -> Void
    let confirmSettingChange: () -> Void
    let cancelSettingChange: () -> Void
    let runDiagnostics: () -> Void
    let startBluetoothProbe: () -> Void
    let readBluetoothBattery: (BluetoothDiscoveryCandidate) -> Void
    let cancelBluetoothProbe: () -> Void
    var cardCapacityGB: Int = CardCapacityStore.defaultGB
    var selectCardCapacity: ((Int) -> Void)? = nil
    var generateTimeConfig: (() -> URL?)? = nil
    var cameraClockSyncedAt: Date? = nil
    var cameraClockSyncFailed: Bool = false
    var syncCameraClock: (() -> Void)? = nil

    @State private var expandedSettingHelpID: UInt32? = nil
    @State private var showsDiagnostics = false
    @State private var showsConfiguration = false
    @State private var timeConfigFile: TimeConfigShareFile?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(alignment: .bottom, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("R1-Plus")
                                .font(.title2.bold())
                            Text("Status and compatible controls")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Text(connectionText)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(state.connection == .connected ? Color(uiColor: .systemGreen) : .secondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityValue(state.connection.accessibilityValue)
                }
                .listRowBackground(Color.clear)

                Section {
                    DeviceStatusRow(title: "GPSOCKET", subtitle: "Local control", value: gpsocketStatus)
                    DeviceStatusRow(title: "RTSP UDP", subtitle: "MJPEG preview", value: rtspStatus)
                    DeviceStatusRow(
                        title: "Bluetooth",
                        subtitle: "Verified profiles",
                        value: state.bluetooth.verifiedProfiles.isEmpty
                            ? L10n.text("Unavailable")
                            : state.bluetooth.verifiedProfiles.joined(separator: ", ")
                    )
                }

                Section {
                    DeviceActionRow(title: "Diagnostics", subtitle: "Known local ports") {
                        showsDiagnostics = true
                    }
                    DeviceActionRow(title: "Configuration", subtitle: "Record, capture, and system") {
                        showsConfiguration = true
                    }
                }
            }
            .navigationTitle("Device")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Refresh", action: refresh)
                        .accessibilityHint("Contacts R1-Plus now to refresh its connection and camera settings.")
                }
            }
            .listStyle(.insetGrouped)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
        .tint(R1Design.accent)
        .sheet(isPresented: $showsDiagnostics) {
            DiagnosticsSheet(state: state, runDiagnostics: runDiagnostics)
        }
        .sheet(isPresented: $showsConfiguration) {
            configurationSheet
                .tint(R1Design.accent)
        }
        .sheet(item: $timeConfigFile) { file in
            ShareSheet(items: [file.url])
        }
    }

    var configurationSheet: some View {
        CameraSettingsSheet {
            cardCapacitySection
            timeSyncSection
            cameraSettings
        }
    }

    private var cardCapacitySection: some View {
        Section {
            Picker("microSD capacity (reference)", selection: Binding(
                get: { cardCapacityGB },
                set: { selectCardCapacity?($0) }
            )) {
                ForEach(CardCapacityOption.allCases) { option in
                    Text(option.label).tag(option.rawValue)
                }
            }
        } header: {
            Text("microSD")
        } footer: {
            Text("R1-Plus does not report total card capacity. This reference value is used only to show usage and warn when the card reaches 95%.")
        }
    }

    private var timeSyncSection: some View {
        Section {
            LabeledContent("Intercom date and time") {
                if let synced = cameraClockSyncedAt {
                    Text(synced, format: .dateTime.day().month().year().hour().minute())
                } else if cameraClockSyncFailed {
                    Text("Synchronization failed")
                } else {
                    Text("Not synchronized")
                }
            }
            if let syncCameraClock {
                Button {
                    syncCameraClock()
                } label: {
                    Label("Synchronize with iPhone", systemImage: "clock.arrow.2.circlepath")
                }
            }
        } header: {
            Text("Date and time")
        } footer: {
            Text("Sends the camera's official Wi-Fi clock command using the iPhone date and time. It is also sent automatically on every connection and after formatting. Bluetooth is audio-only and cannot set the clock.")
        }
    }

    private var gpsocketStatus: String {
        state.connection == .connected ? L10n.text("Reachable") : L10n.text("Not connected")
    }

    private var rtspStatus: String {
        guard state.diagnostics.contains(where: { diagnostic in
            diagnostic.name.uppercased().contains("RTSP") && diagnostic.result == L10n.text("Reachable")
        }) else {
            return L10n.text("Not checked")
        }
        return L10n.text("Ready")
    }

    @ViewBuilder private var cameraSettings: some View {
        switch state.settingsPhase {
        case .idle:
            Section {
                Text("Connect and refresh to load settings from Menu.xml.").foregroundStyle(.secondary)
            } header: { Text("Camera settings") } footer: { settingsFooter }
        case .loading:
            Section {
                HStack { ProgressView(); Text("Loading Menu.xml and current values…") }
            } header: { Text("Camera settings") } footer: { settingsFooter }
        case let .failed(message):
            Section {
                Label(message, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary)
            } header: { Text("Camera settings") } footer: { settingsFooter }
        case .loaded where state.settings.isEmpty:
            Section {
                Text("Menu.xml contains no supported non-Wi-Fi camera settings.").foregroundStyle(.secondary)
            } header: { Text("Camera settings") } footer: { settingsFooter }
        case .loaded:
            ForEach(state.settingGroups) { group in
                Section(group.category.title) {
                    ForEach(group.settings) { settingRow($0) }
                }
            }
            if let message = state.transactionMessage {
                Section {
                    Text(message).font(.subheadline).foregroundStyle(.secondary)
                        .accessibilityLabel("Setting result")
                        .accessibilityValue(message)
                } footer: { settingsFooter }
            } else {
                Section {} footer: { settingsFooter }
            }
        }
    }

    private var settingsFooter: some View {
        Text("Options come from the live or last validated Menu.xml catalog. Selections are saved now and applied sequentially only after a verified connection. Wi-Fi and destructive settings are excluded.")
    }

    @ViewBuilder private func settingRow(_ setting: SafeDeviceSetting) -> some View {
        let descriptor = SettingPolicy.descriptor(for: setting.parameterID)
        VStack(alignment: .leading, spacing: 6) {
            if setting.isEditable {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    settingTitle(for: setting, descriptor: descriptor)
                    Spacer(minLength: 4)
                    Picker("", selection: Binding(
                        get: { setting.pendingValue ?? setting.value },
                        set: { selectSetting(setting.parameterID, $0) }
                    )) {
                        ForEach(setting.options, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                }
                if let pending = setting.pendingValue {
                    HStack {
                        Text(L10n.format("Queued: %@", pending))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.text("Remove queued selection")) {
                            selectSetting(setting.parameterID, setting.value)
                        }
                        .font(.caption)
                    }
                }
                if let outcome = setting.pendingOutcome {
                    Text(outcome.displayText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        settingTitle(for: setting, descriptor: descriptor)
                        Text(setting.detail).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    Text(setting.value)
                        .multilineTextAlignment(.trailing)
                }
            }
            if expandedSettingHelpID == setting.parameterID, let descriptor {
                Text(descriptor.help())
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(R1Design.groupedSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityIdentifier("setting-help-description-\(setting.parameterID)")
            }
        }
        .accessibilityHint(setting.isEditable
            ? L10n.text("Saves this verified option for automatic application after a verified connection. It does not contact the camera now.")
            : L10n.text("This setting is read-only."))
    }

    private func settingTitle(
        for setting: SafeDeviceSetting,
        descriptor: SettingDescriptor?
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(setting.title)
            settingHelpButton(for: setting, descriptor: descriptor)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func settingHelpButton(
        for setting: SafeDeviceSetting,
        descriptor: SettingDescriptor?
    ) -> some View {
        let isExpanded = expandedSettingHelpID == setting.parameterID
        return Button {
            guard descriptor != nil else { return }
            expandedSettingHelpID = expandedSettingHelpID == setting.parameterID ? nil : setting.parameterID
        } label: {
            Image(systemName: "questionmark.circle")
                .symbolVariant(isExpanded ? .fill : .none)
                .font(.system(size: 23, weight: .regular))
                .foregroundStyle(isExpanded ? Color.accentColor : Color.secondary)
                .frame(width: 44, height: 44, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(descriptor == nil)
        .accessibilityLabel(L10n.format(isExpanded ? "Hide help for %@" : "Show help for %@", setting.title))
        .accessibilityHint(isExpanded
            ? L10n.text("Hides the description for this setting.")
            : L10n.text("Shows a description of what this setting does."))
        .accessibilityIdentifier("setting-help-button-\(setting.parameterID)")
    }

    private var connectionText: String {
        switch state.connection { case .connected: L10n.text("Connected"); case .connecting: L10n.text("Connecting"); case .offline: L10n.text("Offline"); case .failed: L10n.text("Unavailable") }
    }

}

private struct DeviceStatusRow: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let value: String

    var body: some View {
        LabeledContent {
            Text(value).multilineTextAlignment(.trailing)
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct DeviceActionRow: View {
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).foregroundStyle(.primary)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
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

struct CameraSettingsSheet<Content: View>: View {
    let content: Content
    @Environment(\.dismiss) private var dismiss

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Menu settings")
                        .font(.headline)
                    Text("Changes are saved offline and applied one by one after the camera is verified, with a fresh read, readback, and rollback.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                content
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Configuration")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { dismiss() }
                }
            }
        }
        .presentationDragIndicator(.visible)
    }
}

private struct DiagnosticsSheet: View {
    let state: DeviceUIState
    let runDiagnostics: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if state.diagnostics.isEmpty {
                        Text("No diagnostics have run.").foregroundStyle(.secondary)
                    }
                    ForEach(state.diagnostics) {
                        LabeledContent($0.name, value: $0.result)
                            .accessibilityValue($0.accessibilityValue)
                    }
                    Button(action: runDiagnostics) {
                        Label("Run bounded checks", systemImage: "stethoscope")
                    }
                    .frame(minHeight: 44)
                } footer: {
                    Text("Checks use only the known R1-Plus host and ports 8080 and 8081. The app never scans the local network.")
                }
            }
            .navigationTitle("Diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDragIndicator(.visible)
    }
}

private struct TimeConfigShareFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
