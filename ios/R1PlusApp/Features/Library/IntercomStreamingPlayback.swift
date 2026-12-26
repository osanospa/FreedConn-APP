import SwiftUI
import UIKit


final class PlaybackFrameBuffer: @unchecked Sendable {
    struct Frame {
        let data: Data
        let time: TimeInterval
    }

    private let lock = NSLock()
    private var frames: [Frame] = []
    private let maximumFrames = 20_000

    func reset() {
        lock.lock(); defer { lock.unlock() }
        frames.removeAll(keepingCapacity: false)
    }

    func append(_ data: Data, at time: TimeInterval) -> Int {
        lock.lock(); defer { lock.unlock() }
        if frames.count < maximumFrames {
            frames.append(Frame(data: data, time: time))
        }
        return frames.count - 1
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return frames.count
    }

    func frame(at index: Int) -> Frame? {
        lock.lock(); defer { lock.unlock() }
        guard frames.indices.contains(index) else { return nil }
        return frames[index]
    }

    func latest() -> Frame? {
        lock.lock(); defer { lock.unlock() }
        return frames.last
    }

    func exportFrames() -> [(data: Data, offset: TimeInterval)] {
        lock.lock(); defer { lock.unlock() }
        guard let first = frames.first else { return [] }
        return frames.map { ($0.data, max(0, $0.time - first.time)) }
    }

    func load(_ cached: [(data: Data, offset: TimeInterval)], baseTime: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        frames = cached.prefix(maximumFrames).map { Frame(data: $0.data, time: baseTime + $0.offset) }
    }

    func firstIndex(atOrAfter time: TimeInterval) -> Int? {
        lock.lock(); defer { lock.unlock() }
        return frames.firstIndex { $0.time >= time }
    }

    func index(offsetSeconds: Double, from index: Int) -> Int {
        lock.lock(); defer { lock.unlock() }
        guard frames.indices.contains(index), !frames.isEmpty else { return max(0, frames.count - 1) }
        let target = frames[index].time + offsetSeconds
        var best = index
        var bestDelta = abs(frames[index].time - target)
        for candidate in frames.indices {
            let delta = abs(frames[candidate].time - target)
            if delta < bestDelta {
                best = candidate
                bestDelta = delta
            }
        }
        return best
    }
}

struct WatchedIntercomVideo: Identifiable {
    let id: String
    let item: LocalMediaItem
}

struct RemotePlaybackPresentation: Identifiable {
    let id = UUID()
    let item: RemoteIntercomMediaItem
}

enum RemotePlaybackUIState: Equatable {
    case idle
    case loading
    case playing(Data)
    case paused(Data)
    case failed(String)
}

struct RemotePlaybackView: View {
    @ObservedObject var model: AppModel

    private var item: RemoteIntercomMediaItem? {
        model.remotePlaybackPresentation?.item
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        if let item {
                            Text(item.name)
                                .font(.headline)
                                .foregroundStyle(.white)
                            Text(item.timestamp, format: .dateTime.day().month().year().hour().minute())
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    Spacer()
                    Button { model.capturePlaybackFrame() } label: {
                        Image(systemName: "camera.fill")
                            .font(.headline)
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    .accessibilityLabel("Save snapshot to Library")
                    Button { model.stopRemotePlayback() } label: {
                        Image(systemName: "xmark")
                            .font(.headline)
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.45), in: Circle())
                    }
                    .accessibilityLabel("Close")
                }
                .padding(.horizontal)
                .padding(.top, 8)
                Spacer()
                controls
                    .padding(.bottom, 24)
            }
            .foregroundStyle(.white)
        }
        .statusBarHidden(false)
    }

    @ViewBuilder private var content: some View {
        switch model.remotePlaybackState {
        case .idle, .loading:
            ProgressView()
                .controlSize(.large)
                .tint(.white)
                .accessibilityLabel("Loading preview")
        case let .playing(data), let .paused(data):
            if let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .ignoresSafeArea()
            } else {
                ProgressView().tint(.white)
            }
        case let .failed(message):
            ContentUnavailableView {
                Label("Preview unavailable", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.white)
            } description: {
                Text(message).foregroundStyle(.white.opacity(0.75))
            }
        }
    }

    @ViewBuilder private var controls: some View {
        switch model.remotePlaybackState {
        case .playing, .paused:
            HStack(spacing: 26) {
                Button { model.seekRemotePlayback(by: -10) } label: {
                    Image(systemName: "gobackward.10")
                        .font(.title2)
                        .frame(width: 52, height: 52)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .accessibilityLabel("Back 10 seconds")
                Button { model.toggleRemotePlaybackPause() } label: {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .font(.title2)
                        .frame(width: 56, height: 56)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .accessibilityLabel(isPaused ? "Play" : "Pause")
                Button { model.seekRemotePlayback(by: 10) } label: {
                    Image(systemName: "goforward.10")
                        .font(.title2)
                        .frame(width: 52, height: 52)
                        .background(.black.opacity(0.55), in: Circle())
                }
                .accessibilityLabel("Forward 10 seconds")
            }
        default:
            EmptyView()
        }
    }

    private var isPaused: Bool {
        if case .paused = model.remotePlaybackState { return true }
        return false
    }
}
