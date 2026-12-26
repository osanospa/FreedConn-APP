import AppIntents
import MediaPlayer

@available(iOS 17.0, *)
struct PlayMusicIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Music"
    static let description = IntentDescription("Plays the current Apple Music queue.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            let player = MPMusicPlayerController.systemMusicPlayer
            if player.playbackState != .playing { player.play() }
        }
        return .result()
    }
}

@available(iOS 17.0, *)
struct PauseMusicIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Music"
    static let description = IntentDescription("Pauses Apple Music playback.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            MPMusicPlayerController.systemMusicPlayer.pause()
        }
        return .result()
    }
}

@available(iOS 17.0, *)
struct NextMusicIntent: AppIntent {
    static let title: LocalizedStringResource = "Next Track"
    static let description = IntentDescription("Skips to the next track in Apple Music.")
    static let openAppWhenRun = false

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            MPMusicPlayerController.systemMusicPlayer.skipToNextItem()
        }
        return .result()
    }
}
