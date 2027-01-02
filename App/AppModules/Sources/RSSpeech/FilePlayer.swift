import AVFAudio
import Foundation

/// 音声ファイルの再生。章・音声解説・録音メモで共通に使う。
@MainActor
public final class FilePlayer {
    public enum Event: Equatable, Sendable {
        case time(Double)
        case finished
        /// 電話などで止められた（true なら、終わったら続けてよい）
        case interrupted, resumable
        case failed
    }
    public var onEvent: @MainActor (Event) -> Void = { _ in }
    public var rate = 1.0 { didSet { player?.rate = Float(rate) } }

    private var player: AVAudioPlayer?
    private let relay = Finish()
    private var ticking: Task<Void, Never>?
    private var watching: Task<Void, Never>?
    private var wasPlaying = false

    public init() {
        relay.onFinish = { [weak self] ok in
            self?.ticking?.cancel()
            self?.onEvent(ok ? .finished : .failed)
        }
    }

    public func load(_ url: URL) throws {
        stop()
        let next = try AVAudioPlayer(contentsOf: url)
        next.enableRate = true
        next.rate = Float(rate)
        next.delegate = relay
        _ = next.prepareToPlay()
        player = next
    }

    public var isPlaying: Bool { player?.isPlaying ?? false }
    public var duration: Double { player?.duration ?? 0 }
    public var time: Double { player?.currentTime ?? 0 }

    public func play() throws {
        guard let player else { return }
        do { try AudioRoute.activate(.listening) } catch { throw PlaybackError.cannotActivate }
        watchInterruptions()
        guard player.play() else {
            if AVAudioSession.sharedInstance().currentRoute.outputs.isEmpty { throw PlaybackError.noOutput }
            throw PlaybackError.cannotStart
        }
        ticking?.cancel()
        // 画面の追従は 0.1 秒ごとで足りる。ロック中も、音が流れている間は動く（要Mac確認 S9）
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, self.isPlaying else { return }
                self.onEvent(.time(self.time))
            }
        }
    }
    public func pause() { player?.pause(); ticking?.cancel() }
    public func seek(to time: Double) { player?.currentTime = min(duration, max(0, time)) }
    public func stop() {
        ticking?.cancel(); watching?.cancel(); watching = nil
        player?.stop(); player = nil
        AudioRoute.release(.listening)
    }

    private func watchInterruptions() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            for await info in NotificationCenter.default.notifications(named: AVAudioSession.interruptionNotification).map(Interruption.init) {
                guard let self else { return }
                switch info {
                case .began: self.wasPlaying = self.isPlaying || self.wasPlaying; self.pause(); self.onEvent(.interrupted)
                case .ended(let resume):
                    if resume, self.wasPlaying { self.onEvent(.resumable) }
                    self.wasPlaying = false
                case .other: break
                }
            }
        }
    }

    private enum Interruption: Sendable {
        case began, ended(Bool), other
        init(_ note: Notification) {
            // 値は UInt で入っている（1 = 始まり、0 = 終わり）。型の名前は iOS 27 で変わったので、数で見る。
            switch note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt {
            case 1: self = .began
            case 0: self = .ended(((note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0) & 1 != 0)
            default: self = .other
            }
        }
    }
}

@MainActor
private final class Finish: NSObject, AVAudioPlayerDelegate {
    var onFinish: @MainActor (Bool) -> Void = { _ in }
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully ok: Bool) { onFinish(ok) }
    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) { onFinish(false) }
}

/// 再生を始められなかった理由。画面には、この説明と次にすることが出る。
enum PlaybackError: Error, LocalizedError {
    case noOutput, cannotStart, cannotActivate
    var errorDescription: String? {
        switch self {
        case .noOutput: "音の出力先がありません。音量と出力先を確かめてください。シミュレータでは、Mac 側に音の出力が要ります"
        case .cannotStart: "音声を再生できませんでした。音量と出力先を確かめてください。直らなければ、音声を作り直してください"
        case .cannotActivate: "音の出力を使える状態にできませんでした。音量と出力先を確かめて、もう一度試してください"
        }
    }
}
