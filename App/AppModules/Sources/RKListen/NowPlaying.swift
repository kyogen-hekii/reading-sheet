import Foundation
import MediaPlayer

/// ロック画面とコントロールセンターの表示・操作。
@MainActor
final class NowPlaying {
    private var isConnected = false

    func connect(_ player: ChapterPlayer) {
        guard !isConnected else { return }
        isConnected = true
        let center = MPRemoteCommandCenter.shared()
        on(center.playCommand) { [weak player] _ in player?.play() }
        on(center.pauseCommand) { [weak player] _ in player?.pause() }
        on(center.togglePlayPauseCommand) { [weak player] _ in player?.toggle() }
        center.skipForwardCommand.preferredIntervals = [15]
        center.skipBackwardCommand.preferredIntervals = [15]
        on(center.skipForwardCommand) { [weak player] _ in player?.skip(15) }
        on(center.skipBackwardCommand) { [weak player] _ in player?.skip(-15) }
        on(center.changePlaybackPositionCommand) { [weak player] position in if let position { player?.seek(to: position) } }
    }

    /// 操作はメインのスレッドで届くとは書かれていないので、値だけ取り出してからメインに移す。
    private func on(_ command: MPRemoteCommand, _ action: @escaping @MainActor @Sendable (Double?) -> Void) {
        _ = command.addTarget { @Sendable event in
            let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime
            Task { @MainActor in action(position) }
            return .success
        }
    }

    func update(_ player: ChapterPlayer) {
        guard let chapter = player.playable?.chapter else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: chapter.chapter.title,
            MPMediaItemPropertyAlbumTitle: chapter.bookTitle,
            MPMediaItemPropertyPlaybackDuration: player.model.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: player.model.time,
            MPNowPlayingInfoPropertyPlaybackRate: player.isPlaying ? player.rate : 0,
        ]
    }
}
