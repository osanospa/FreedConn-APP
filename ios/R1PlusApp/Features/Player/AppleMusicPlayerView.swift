import AVKit
import MediaPlayer
import SwiftUI
import UIKit

struct AppleMusicMiniPlayer: View {
    @ObservedObject var model: AppleMusicPlayerModel
    let openPlayer: () -> Void
    private var accent: Color { R1Design.accent }

    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .center, spacing: 14) {
                artwork
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.hasItem ? model.title : "Apple Music")
                        .font(.title3.bold())
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(model.hasItem ? (model.artist.isEmpty ? "Apple Music" : model.artist) : "Nothing playing")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(model.hasItem ? accent : .secondary)
                        .lineLimit(1)
                    if model.hasItem, !model.album.isEmpty {
                        Text(model.album)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Button(action: openPlayer) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(R1Design.raisedGroupedSurface, in: Circle())
                }
                .foregroundStyle(.primary)
                .accessibilityLabel("Open full player")
            }

            if model.hasItem {
                VStack(spacing: 4) {
                    Slider(
                        value: Binding(get: { model.currentTime }, set: { model.seek(to: $0) }),
                        in: 0...max(model.duration, 0.1)
                    )
                    .tint(R1Design.accent)
                    .disabled(model.duration <= 0)
                    .accessibilityLabel("Playback position")
                    HStack {
                        Text(timeText(model.currentTime))
                        Spacer()
                        Text("-" + timeText(max(0, model.duration - model.currentTime)))
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }

                HStack(spacing: 0) {
                    control("shuffle", active: model.shuffleMode != .off) { model.toggleShuffle() }
                        .accessibilityLabel("Shuffle")
                    Spacer()
                    control("backward.fill", active: false) { model.previousTrack() }
                        .accessibilityLabel("Previous track")
                    Spacer()
                    Button { model.togglePlayPause() } label: {
                        Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.primary)
                            .frame(width: 64, height: 64)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                    Spacer()
                    control("forward.fill", active: false) { model.nextTrack() }
                        .accessibilityLabel("Next track")
                    Spacer()
                    control(model.repeatMode == .one ? "repeat.1" : "repeat", active: model.repeatMode != .none) { model.cycleRepeat() }
                        .accessibilityLabel("Repeat")
                }
            } else {
                HStack(spacing: 12) {
                    Button("Open Apple Music") {
                        if let url = URL(string: "music://") { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                    Button("Open full player") { openPlayer() }
                        .buttonStyle(.bordered)
                }
                .controlSize(.large)
            }
        }
        .padding(18)
        .background(cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 16, y: 8)
        .onAppear { model.start() }
    }

    @ViewBuilder private var cardBackground: some View {
        R1Design.groupedSurface
            .overlay(R1Design.raisedGroupedSurface.opacity(0.35))
    }

    private var artwork: some View {
        Group {
            if let artwork = model.artwork {
                Image(uiImage: artwork).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [accent.opacity(0.95), Color.black.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.title.weight(.semibold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: 92, height: 92)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 5)
    }

    private func control(_ symbol: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(active ? accent : .primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
    }

    private func timeText(_ time: TimeInterval) -> String {
        let total = max(0, Int(time.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

struct AppleMusicPlayerView: View {
    @StateObject private var model = AppleMusicPlayerModel.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var accent: Color { R1Design.accent }

    var body: some View {
        ZStack {
            background
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 12)
                content
                Spacer(minLength: 12)
                bottomBar
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 18)
        }
        .preferredColorScheme(.dark)
        .onAppear { model.start() }
    }

    private var background: some View {
        ZStack {
            Color(uiColor: .systemGroupedBackground)
            if let artwork = model.artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 80)
                    .opacity(0.18)
            }
        }
        .ignoresSafeArea()
    }

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "chevron.down")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Close")
            Spacer()
            VStack(spacing: 1) {
                Text("Now Playing")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.white.opacity(0.65))
                Text("Apple Music")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.45))
            }
            Spacer()
            Menu {
                Button { openURL(URL(string: "music://")!) } label: { Label("Open Apple Music", systemImage: "arrow.up.forward.app") }
                Divider()
                Button {
                    openURL(URL(string: UIApplication.openSettingsURLString)!)
                } label: { Label("Music library access", systemImage: "lock.open") }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("More options")
        }
        .foregroundStyle(.white)
    }

    @ViewBuilder private var content: some View {
        switch model.authorization {
        case .denied, .restricted:
            permissionDenied
        case .notDetermined:
            permissionPrompt
        default:
            if model.hasItem {
                nowPlaying
            } else {
                emptyPlayer
            }
        }
    }

    private var permissionPrompt: some View {
        VStack(spacing: 18) {
            Image(systemName: "music.note")
                .font(.system(size: 64))
                .foregroundStyle(.white.opacity(0.7))
            Text("Allow access to Apple Music")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("R1-Plus shows and controls what is playing in Apple Music using your music library permission.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.7))
            Button("Allow music access") { model.requestAccess() }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .controlSize(.large)
        }
    }

    private var permissionDenied: some View {
        VStack(spacing: 18) {
            Image(systemName: "music.note.list")
                .font(.system(size: 60))
                .foregroundStyle(.white.opacity(0.7))
            Text("Music access is off")
                .font(.title2.bold())
                .foregroundStyle(.white)
            Text("Enable Media & Apple Music access in Settings to show and control playback from R1-Plus.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.7))
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(.borderedProminent)
            .tint(accent)
            .controlSize(.large)
        }
    }

    private var emptyPlayer: some View {
        VStack(spacing: 20) {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.white.opacity(0.08))
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    Image(systemName: "music.note")
                        .font(.system(size: 86, weight: .medium))
                        .foregroundStyle(.white.opacity(0.35))
                }
                .frame(maxWidth: 320)
            VStack(spacing: 6) {
                Text("Nothing playing")
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                Text("Choose music from your library or start Apple Music.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white.opacity(0.65))
            }
            Button("Open Apple Music") {
                if let url = URL(string: "music://") { openURL(url) }
            }
            .buttonStyle(.borderedProminent)
            .tint(accent)
            .controlSize(.large)
        }
    }

    private var nowPlaying: some View {
        VStack(spacing: 18) {
            artworkView
            VStack(spacing: 5) {
                Text(model.title)
                    .font(.title2.bold())
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(model.artist.isEmpty ? "Apple Music" : model.artist)
                    .font(.title3)
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !model.album.isEmpty {
                    Text(model.album)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

            VStack(spacing: 6) {
                Slider(
                    value: Binding(
                        get: { model.currentTime },
                        set: { model.seek(to: $0) }
                    ),
                    in: 0...max(model.duration, 0.1)
                )
                .tint(.white.opacity(0.85))
                .disabled(model.duration <= 0)
                .accessibilityLabel("Playback position")
                HStack {
                    Text(timeText(model.currentTime))
                    Spacer()
                    Text("-\(timeText(max(0, model.duration - model.currentTime)))")
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            }

            HStack(spacing: 0) {
                controlButton(systemName: "shuffle", active: model.shuffleMode != .off) { model.toggleShuffle() }
                    .accessibilityLabel("Shuffle")
                Spacer()
                controlButton(systemName: "backward.fill", active: false) { model.previousTrack() }
                    .accessibilityLabel("Previous track")
                Spacer()
                Button { model.togglePlayPause() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 74, height: 74)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                Spacer()
                controlButton(systemName: "forward.fill", active: false) { model.nextTrack() }
                    .accessibilityLabel("Next track")
                Spacer()
                controlButton(systemName: repeatSymbol, active: model.repeatMode != .none) { model.cycleRepeat() }
                    .accessibilityLabel("Repeat")
            }
            .padding(.top, 2)
        }
    }

    private var artworkView: some View {
        Group {
            if let artwork = model.artwork {
                Image(uiImage: artwork)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: [accent.opacity(0.85), Color.black], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note")
                        .font(.system(size: 84, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 330)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.55), radius: 24, y: 14)
    }

    private var bottomBar: some View {
        HStack(spacing: 14) {
            RoutePickerView()
                .frame(width: 44, height: 44)
                .accessibilityLabel("Audio output")
            Image(systemName: "speaker.fill")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.55))
            SystemVolumeSlider()
                .frame(height: 32)
                .accessibilityLabel("Volume")
            Image(systemName: "speaker.wave.3.fill")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.55))
        }
        .foregroundStyle(.white)
    }

    private var repeatSymbol: String {
        switch model.repeatMode {
        case .one: "repeat.1"
        default: "repeat"
        }
    }

    private func controlButton(systemName: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.title2.weight(.semibold))
                .foregroundStyle(active ? accent : .primary)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
    }

    private func timeText(_ time: TimeInterval) -> String {
        let total = max(0, Int(time.rounded()))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct SystemVolumeSlider: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: .zero)
        view.showsRouteButton = false
        view.tintColor = .white
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}

private struct RoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = .systemBlue
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

