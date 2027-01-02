import Foundation
import RSAppCore
import RSObjectsCore
import RSSpeech
import RSSpeechCore

/// 章の再生（§5.5、画面C の「聞く」）。
///
/// 時計はファイルの再生が持ち、いつ何を知らせるかは `PlayerModel` が決める。
@MainActor
public final class ChapterPlayer {
    public enum Event: Equatable, Sendable {
        /// 再生・一時停止・位置が変わった
        case changed
        case started(chapterID: String), nearEnd(chapterID: String), ended(chapterID: String)
        case cue(SpeechSegment.Key)
        case figure(String)
        case failed(String)
    }
    public var onEvent: @MainActor (Event) -> Void = { _ in }

    public private(set) var playable: Playable?
    public private(set) var model = PlayerModel(table: CueTable(chapterID: "", audio: "", cues: []))
    public var rate = 1.0 { didSet { file.rate = rate; nowPlaying.update(self) } }

    private let file = FilePlayer()
    private let nowPlaying = NowPlaying()
    /// 問うために止めた。終わったら続ける
    private var isHeld = false

    public init() {
        file.onEvent = { [weak self] in self?.receive($0) }
        nowPlaying.connect(self)
    }

    public var isPlaying: Bool { model.state == .playing }
    public var chapterID: String? { playable?.chapter.chapter.id }

    public func load(_ next: Playable, at time: Double = 0) throws {
        try file.load(next.audio)
        file.rate = rate
        playable = next
        model = PlayerModel(table: next.table, duration: file.duration)
        if time > 0 { model.seek(to: time); file.seek(to: time) }
        nowPlaying.update(self)
        onEvent(.changed)
    }

    public func play() {
        guard playable != nil else { return }
        isHeld = false
        let events = model.play()
        file.seek(to: model.time)
        do { try file.play() } catch { model.pause(); onEvent(.failed(error.localizedDescription)); return }
        emit(events)
        changed()
    }
    public func pause() { isHeld = false; hold() }
    public func toggle() { if isPlaying { pause() } else { play() } }
    public func seek(to time: Double) { model.seek(to: time); file.seek(to: model.time); changed() }
    public func skip(_ seconds: Double) { seek(to: model.time + seconds) }
    /// 前の区間・次の区間へ。
    public func step(forward: Bool) { seek(to: ListenChapter.step(model.table, from: model.time, forward: forward)) }

    /// マイクを使う間だけ止める（§5.5）。
    public func holdForAsking() { guard isPlaying else { return }; hold(); isHeld = true }
    public func resumeAfterAsking() { if isHeld { play() } }

    private func hold() { model.pause(); file.pause(); changed() }

    /// 今の区間（または今出ている図）を拾う。再生は止めない。
    public func pick(_ kind: PickDraft.Kind, text: String? = nil) -> PickDraft? {
        playable?.chapter.pick(kind, at: model.currentKey, text: text, figure: model.currentFigure)
    }

    private func receive(_ event: FilePlayer.Event) {
        switch event {
        case .time(let t): emit(model.advance(to: t))
        case .finished: emit(model.finish()); changed()
        case .interrupted: if isPlaying { model.pause(); changed() }
        case .resumable: play()
        case .failed: model.pause(); onEvent(.failed("音声を再生できませんでした。音量と出力先を確かめてください。直らなければ、音声を作り直してください")); changed()
        }
    }
    private func emit(_ events: [PlayerModel.Event]) {
        guard let id = chapterID else { return }
        for e in events {
            switch e {
            case .started: onEvent(.started(chapterID: id))
            case .nearEnd: onEvent(.nearEnd(chapterID: id))
            case .ended: onEvent(.ended(chapterID: id))
            case .cue(let key): onEvent(.cue(key))
            case .figure(let f): onEvent(.figure(f))
            }
        }
    }
    private func changed() { nowPlaying.update(self); onEvent(.changed) }
}
