import AVFoundation
import AVKit
import SwiftUI

struct NativeVideoPlayerScreen: View {
    let item: LocalMediaItem
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var snapshotMessage: String?

    private var fileExists: Bool {
        FileManager.default.fileExists(atPath: item.fileURL.path)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let player {
                    NativeAVPlayerController(player: player)
                        .ignoresSafeArea(edges: .bottom)
                } else if fileExists {
                    ProgressView()
                } else {
                    ContentUnavailableView(
                        "Video unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text("The downloaded file is no longer available.")
                    )
                }
            }
            .navigationTitle(item.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { captureFullResolutionFrame() } label: {
                        Image(systemName: "camera.fill")
                            .frame(width: 44, height: 44)
                    }
                    .disabled(player == nil)
                    .accessibilityLabel("Save snapshot to Library")
                }
            }
        }
        .tint(R1Design.accent)
        .onAppear {
            guard fileExists else { return }
            let player = AVPlayer(url: item.fileURL)
            player.actionAtItemEnd = .pause
            self.player = player
            player.play()
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
        .alert("Snapshot saved to Library", isPresented: Binding(
            get: { snapshotMessage != nil },
            set: { if !$0 { snapshotMessage = nil } }
        )) {
            Button("OK", role: .cancel) { snapshotMessage = nil }
        } message: {
            Text(snapshotMessage ?? "")
        }
    }

    private func captureFullResolutionFrame() {
        guard let player else { return }
        let time = player.currentTime()
        let url = item.fileURL
        Task {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            do {
                let result = try await generator.image(at: time)
                let image = UIImage(cgImage: result.image)
                guard let data = image.jpegData(compressionQuality: 0.95) else { return }
                let directory = AppModel.appMediaDirectory()
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "yyyyMMdd-HHmmss"
                let name = "capture-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(6)).jpg"
                try data.write(to: directory.appendingPathComponent(name), options: [.withoutOverwriting])
                snapshotMessage = L10n.text("Snapshot saved to Library")
            } catch {
                snapshotMessage = L10n.text("Snapshot could not be saved")
            }
        }
    }
}

private struct NativeAVPlayerController: UIViewControllerRepresentable {
    let player: AVPlayer

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        controller.player = player
        controller.showsPlaybackControls = true
        controller.allowsPictureInPicturePlayback = true
        controller.videoGravity = .resizeAspect
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {
        if controller.player !== player { controller.player = player }
    }
}
