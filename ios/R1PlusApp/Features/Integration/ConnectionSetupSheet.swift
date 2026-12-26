import SwiftUI

struct ConnectionSetupSheet: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationStack {
            Form {
                Section("Camera Wi-Fi") {
                    LabeledContent("Network name", value: model.connectionSetup.ssid)
                    HStack {
                        Group {
                            if model.connectionSetup.revealsPassword {
                                TextField("Password", text: $model.connectionSetup.password)
                            } else {
                                SecureField("Password", text: $model.connectionSetup.password)
                            }
                        }
                        .textContentType(.password)
                        Button {
                            model.connectionSetup.revealsPassword.toggle()
                        } label: {
                            Image(systemName: model.connectionSetup.revealsPassword ? "eye.slash" : "eye")
                        }
                        .accessibilityLabel(model.connectionSetup.revealsPassword ? "Hide password" : "Show password")
                    }
                    HStack {
                        Button("Save password") { Task { await model.saveWiFiPassword() } }
                            .disabled(model.connectionSetup.password.count < 8)
                        Spacer()
                        Button("Delete saved password", role: .destructive) {
                            Task { await model.deleteSavedWiFiPassword() }
                        }
                    }
                    Text("Open iPhone Settings > Wi-Fi, select Freedconn, enter the camera password there, then return to this app.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Section("Why manual connection is needed") {
                    Label("This Personal Team build cannot request Apple's Hotspot Configuration capability.", systemImage: "person.crop.circle.badge.exclamationmark")
                    Label("The app verifies only the known local camera endpoint after you return.", systemImage: "checkmark.shield")
                    Text("The password is stored only in this iPhone's protected Keychain when you choose Save password.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Internet while connected") {
                    Label("R1-Plus Wi-Fi has no internet. Turn on Connectivity Assist in iPhone Settings > Wi-Fi if you want iOS to use cellular data alongside it.", systemImage: "network")
                    Text("This app cannot change or verify Connectivity Assist. Cellular data use and availability depend on your carrier, roaming, Low Data Mode, and the app using the internet.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if model.connectionSetup.phase == .verifiedSuccess {
                    Section {
                        Label("Connection successful", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                }
                if case let .failed(message) = model.connectionSetup.phase {
                    Section("Connection unavailable") {
                        Text(message).foregroundStyle(.secondary)
                        Button("Verify connection", action: model.startManualConnectionVerification)
                            .disabled(isBusy)
                    }
                }
                if model.connectionSetup.phase == .retrying {
                    Section { Label("Retrying the known camera endpoint…", systemImage: "arrow.triangle.2.circlepath") }
                }
            }
            .navigationTitle("Set Up R1-Plus")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { Task { await model.cancelConnectionSetup() } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Verify connection", action: model.startManualConnectionVerification)
                        .disabled(isBusy)
                }
            }
            .overlay {
                if isBusy {
                    ProgressView("Connecting…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: R1Design.cornerRadius, style: .continuous))
                }
            }
        }
        .tint(R1Design.accent)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isBusy)
        .onDisappear { Task { await model.connectionSetupDidDismiss() } }
    }

    private var isBusy: Bool {
        switch model.connectionSetup.phase { case .connecting, .retrying: true; default: false }
    }
}
