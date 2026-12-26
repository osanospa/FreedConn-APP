import MediaPlayer
import UIKit

private struct PlayerSnapshot: @unchecked Sendable {
    let hasItem: Bool
    let title: String
    let artist: String
    let album: String
    let artwork: UIImage?
    let duration: TimeInterval
    let currentTime: TimeInterval
    let playbackState: MPMusicPlaybackState
    let shuffleMode: MPMusicShuffleMode
    let repeatMode: MPMusicRepeatMode
}

/// Reads MediaPlayer state off the main actor because artwork and streaming
/// metadata can block while the media daemon resolves them.
private final class SystemMusicReader: @unchecked Sendable {
    let player = MPMusicPlayerController.systemMusicPlayer

    func snapshot() -> PlayerSnapshot {
        let state = player.playbackState
        let shuffle = player.shuffleMode
        let repeatMode = player.repeatMode
        let time = player.currentPlaybackTime
        guard let item = player.nowPlayingItem else {
            return PlayerSnapshot(hasItem: false, title: "", artist: "", album: "", artwork: nil, duration: 0, currentTime: 0, playbackState: state, shuffleMode: shuffle, repeatMode: repeatMode)
        }
        return PlayerSnapshot(
            hasItem: true,
            title: item.title ?? L10n.text("Unknown title"),
            artist: item.artist ?? item.albumArtist ?? "",
            album: item.albumTitle ?? "",
            artwork: item.artwork?.image(at: CGSize(width: 700, height: 700)),
            duration: item.playbackDuration.isFinite ? item.playbackDuration : 0,
            currentTime: time.isFinite ? max(0, time) : 0,
            playbackState: state,
            shuffleMode: shuffle,
            repeatMode: repeatMode
        )
    }
}

@MainActor
final class AppleMusicPlayerModel: ObservableObject {
    static let shared = AppleMusicPlayerModel()
    private let reader = SystemMusicReader()
    private var player: MPMusicPlayerController { reader.player }

    @Published private(set) var authorization: MPMediaLibraryAuthorizationStatus = MPMediaLibrary.authorizationStatus()
    @Published private(set) var hasItem = false
    @Published private(set) var title = ""
    @Published private(set) var artist = ""
    @Published private(set) var album = ""
    @Published private(set) var artwork: UIImage?
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var currentTime: TimeInterval = 0
    @Published private(set) var playbackState: MPMusicPlaybackState = .stopped
    @Published private(set) var shuffleMode: MPMusicShuffleMode = .off
    @Published private(set) var repeatMode: MPMusicRepeatMode = .none

    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var attached = false
    private var refreshing = false

    init() {
        authorization = MPMediaLibrary.authorizationStatus()
    }

    deinit {
        timer?.invalidate()
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
        reader.player.endGeneratingPlaybackNotifications()
    }

    var isPlaying: Bool { playbackState == .playing }
    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(1, max(0, currentTime / duration))
    }

    func start() {
        let status = MPMediaLibrary.authorizationStatus()
        authorization = status
        if status == .authorized {
            attach()
        } else if status == .notDetermined {
            requestAccess()
        }
    }

    func requestAccess() {
        MPMediaLibrary.requestAuthorization { [weak self] status in
            Task { @MainActor in
                self?.authorization = status
                if status == .authorized { self?.attach() }
            }
        }
    }

    private func attach() {
        guard !attached else { refresh(); return }
        attached = true
        player.beginGeneratingPlaybackNotifications()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .MPMusicPlayerControllerNowPlayingItemDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        })
        observers.append(center.addObserver(forName: .MPMusicPlayerControllerPlaybackStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        })
        timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
        refresh()
    }

    func refresh() {
        guard attached, !refreshing else { return }
        refreshing = true
        let reader = self.reader
        Task.detached { [weak self] in
            let snapshot = reader.snapshot()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.apply(snapshot)
                self.refreshing = false
            }
        }
    }

    private func apply(_ snapshot: PlayerSnapshot) {
        hasItem = snapshot.hasItem
        title = snapshot.title
        artist = snapshot.artist
        album = snapshot.album
        artwork = snapshot.artwork
        duration = snapshot.duration
        currentTime = snapshot.duration > 0 ? min(snapshot.currentTime, snapshot.duration) : snapshot.currentTime
        playbackState = snapshot.playbackState
        shuffleMode = snapshot.shuffleMode
        repeatMode = snapshot.repeatMode
    }

    private func scheduleRefresh() {
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            self?.refresh()
            try? await Task.sleep(for: .milliseconds(650))
            self?.refresh()
        }
    }

    func togglePlayPause() {
        if player.playbackState == .playing {
            player.pause()
            playbackState = .paused
        } else {
            player.play()
            playbackState = .playing
        }
        scheduleRefresh()
    }

    func nextTrack() {
        player.skipToNextItem()
        scheduleRefresh()
    }

    func previousTrack() {
        if player.currentPlaybackTime > 3 {
            player.currentPlaybackTime = 0
            currentTime = 0
        } else {
            player.skipToPreviousItem()
        }
        scheduleRefresh()
    }

    func seek(to seconds: TimeInterval) {
        let clamped = max(0, min(seconds, duration > 0 ? duration : seconds))
        player.currentPlaybackTime = clamped
        currentTime = clamped
        scheduleRefresh()
    }

    func toggleShuffle() {
        let next: MPMusicShuffleMode = shuffleMode == .songs ? .off : .songs
        player.shuffleMode = next
        shuffleMode = next
        scheduleRefresh()
    }

    func cycleRepeat() {
        let next: MPMusicRepeatMode
        switch repeatMode {
        case .none: next = .all
        case .all: next = .one
        default: next = .none
        }
        player.repeatMode = next
        repeatMode = next
        scheduleRefresh()
    }
}
