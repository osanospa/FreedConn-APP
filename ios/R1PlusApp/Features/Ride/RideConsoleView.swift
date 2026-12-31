import SwiftUI

struct RideConsoleView: View {
    let state: RideConsoleState
    let setUpConnection: () -> Void
    let startPreview: () -> Void
    let stopPreview: () -> Void
    let prepareCamera: () -> Void
    let openPlayer: () -> Void
    @StateObject private var musicPlayer = AppleMusicPlayerModel.shared
    @StateObject private var bluetoothRoute = BluetoothRouteMonitor.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: R1Design.sectionSpacing) {
                    header
                    AppleMusicMiniPlayer(model: musicPlayer, openPlayer: openPlayer)
                    CameraHeroView(state: state.camera, setUpConnection: setUpConnection, startPreview: startPreview, stopPreview: stopPreview)
                    readiness
                    prepareCard
                }
                .padding(.horizontal)
                .padding(.bottom, 96)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Ride")
            .navigationBarTitleDisplayMode(.large)
        }
        .tint(R1Design.accent)
        .animation(reduceMotion ? nil : .default, value: state.camera.presentation)
    }

    private var isConnected: Bool {
        state.readiness.items.contains { $0.kind == .cameraLink && $0.isReady }
    }

    private var bluetoothConnected: Bool { bluetoothRoute.isBluetoothConnected }
    private var anyConnection: Bool { isConnected || bluetoothConnected }
    private var connectionAccessibilityValue: String {
        switch (isConnected, bluetoothConnected) {
        case (true, true): L10n.text("Connected via Wi-Fi and Bluetooth")
        case (true, false): L10n.text("Connected via Wi-Fi")
        case (false, true): L10n.text("Connected via Bluetooth")
        default: state.deviceStatus
        }
    }


    @ViewBuilder private var connectionLabel: some View {
        let icon = anyConnection ? "checkmark.circle.fill" : "exclamationmark.circle.fill"
        let text = anyConnection ? L10n.text("Connected") : state.deviceStatus
        Group {
            if anyConnection && isConnected && bluetoothConnected {
                ZStack {
                    connectionContent(icon: icon, text: text)
                        .foregroundStyle(Color(uiColor: .systemGreen))
                        .mask(DiagonalSplitShape(topRight: false))
                    connectionContent(icon: icon, text: text)
                        .foregroundStyle(Color(uiColor: .systemBlue))
                        .mask(DiagonalSplitShape(topRight: true))
                }
            } else if anyConnection && isConnected {
                connectionContent(icon: icon, text: text)
                    .foregroundStyle(Color(uiColor: .systemGreen))
            } else if anyConnection && bluetoothConnected {
                connectionContent(icon: icon, text: text)
                    .foregroundStyle(Color(uiColor: .systemBlue))
            } else {
                connectionContent(icon: icon, text: text)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
        .accessibilityValue(connectionAccessibilityValue)
    }

    private func connectionContent(icon: String, text: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
            Text(text)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(state.deviceName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            connectionLabel
        }
        .onAppear { bluetoothRoute.refresh() }
    }

    private var readiness: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { readinessHeading; Spacer(); readinessCount }
                VStack(alignment: .leading, spacing: 8) { readinessHeading; readinessCount }
            }
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: LayoutPolicy.rideReadinessColumnCount),
                spacing: 10
            ) {
                ForEach(state.readiness.items) { ReadinessCard(item: $0) }
            }
        }
    }

    private var readinessHeading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(state.readiness.isFullyReady ? "Ready to ride" : "Review the camera").font(.title2.bold())
            Text("Checked just now").font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private var readinessCount: some View {
        Text(state.readiness.compactStatusText)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(state.readiness.isFullyReady ? Color(uiColor: .systemGreen) : Color(uiColor: .systemOrange))
    }

    private var prepareCard: some View {
        Button(action: prepareCamera) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(state.prepareReminder.title).font(.headline)
                    Text(L10n.text("Automatic checks · audio alert if needed"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                chevron
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).premiumSurface()
        .disabled(state.preRideCheck.isRunning)
        .accessibilityValue(state.preRideCheck.accessibilityValue)
        .accessibilityHint(L10n.text("Runs automatic foreground readiness checks. A problem may be announced over the current iPhone audio route."))
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").foregroundStyle(.secondary)
    }
}

private struct CameraHeroView: View {
    let state: CameraHeroState
    let setUpConnection: () -> Void
    let startPreview: () -> Void
    let stopPreview: () -> Void

    var body: some View {
        Group {
            if state.presentation == .live, let data = state.frameJPEG, let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, minHeight: 320, maxHeight: 320)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: R1Design.mediaCornerRadius, style: .continuous))
                    .accessibilityLabel("Decoded live camera frame")
                    .accessibilityValue(state.title)
            } else {
                fallbackCard
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Camera preview")
        .accessibilityValue("\(stateLabel). \(state.title). \(state.detail)")
    }

    private var fallbackCard: some View {
        ZStack(alignment: .bottomLeading) {
            Color(uiColor: .secondarySystemGroupedBackground)
            decorativeRoad
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    StatusPill(text: stateLabel, systemImage: stateSymbol, tint: R1Design.accent)
                    Spacer()
                }
                Spacer(minLength: 30)
                Text(state.title).font(.title2.bold())
                Text(state.detail).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                action
            }
            .padding(18)
        }
        .frame(minHeight: 280)
        .clipShape(RoundedRectangle(cornerRadius: R1Design.mediaCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: R1Design.mediaCornerRadius, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.35))
        }
    }

    @ViewBuilder private var action: some View {
        switch state.presentation {
        case .offline, .permissionRequired:
            Button(action: setUpConnection) { Label("Configure connection", systemImage: "wifi") }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        case .stopped:
            Button(action: startPreview) { Label("Start live preview", systemImage: "play.fill") }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        case .connecting:
            Button(action: stopPreview) { Label("Stop preview", systemImage: "stop.fill") }
                .buttonStyle(.bordered)
                .controlSize(.large)
        case .live:
            Button(action: stopPreview) { Label("Stop preview", systemImage: "stop.fill") }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .hidden()
        case .unavailable:
            Label("Preview and capture disabled", systemImage: "video.slash")
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44)
        }
    }

    private var decorativeRoad: some View {
        GeometryReader { geometry in
            Path { path in
                path.move(to: CGPoint(x: geometry.size.width * 0.65, y: 0))
                path.addLine(to: CGPoint(x: geometry.size.width * 0.33, y: geometry.size.height))
            }
            .stroke(Color(uiColor: .separator).opacity(0.25), lineWidth: 2)
        }
        .accessibilityHidden(true)
    }

    private var stateLabel: String {
        switch state.presentation {
        case .live: L10n.text("LIVE · LOCAL")
        case .connecting: L10n.text("CONNECTING")
        case .stopped: L10n.text("STOPPED")
        case .unavailable: L10n.text("UNAVAILABLE")
        case .permissionRequired: L10n.text("PERMISSION")
        case .offline: L10n.text("OFFLINE")
        }
    }

    private var stateSymbol: String {
        switch state.presentation {
        case .live: "dot.radiowaves.left.and.right"
        case .connecting: "arrow.triangle.2.circlepath"
        case .stopped: "stop.circle"
        case .unavailable: "video.slash"
        case .permissionRequired: "hand.raised.fill"
        case .offline: "wifi.slash"
        }
    }
}

private struct ReadinessCard: View {
    let item: ReadinessItem
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            Label(item.detail, systemImage: item.isReady ? "checkmark.circle.fill" : "minus.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(item.isReady ? Color(uiColor: .systemGreen) : Color(uiColor: .systemOrange))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .premiumSurface()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.kind == .storage ? L10n.text("microSD storage") : item.title)
        .accessibilityValue(item.kind == .storage && item.isReady ? L10n.format("Used %@", item.detail) : item.detail)
    }
}

#Preview("Offline") { RideConsoleView(state: .initial, setUpConnection: {}, startPreview: {}, stopPreview: {}, prepareCamera: {}, openPlayer: {}) }


private struct DiagonalSplitShape: Shape {
    let topRight: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if topRight {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        }
        path.closeSubpath()
        return path
    }
}
