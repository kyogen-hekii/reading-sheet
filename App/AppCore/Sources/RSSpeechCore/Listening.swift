import Foundation

/// 話し終わりの判定（§5.6 の 3: 1.2 秒の無音）。
public struct EndpointDetector: Sendable {
    public enum Decision: Equatable, Sendable { case waiting, speaking, ended, nothingHeard }

    public var silence: Double
    /// 何も話さないまま、これだけたったらやめる
    public var patience: Double
    /// 周りの音より、これだけ大きければ声とみなす（dB）
    public var margin: Double
    private var floor: Double?
    private var started: Double?
    private var lastVoice: Double?
    private var hasSpoken = false

    public init(silence: Double = 1.2, patience: Double = 8, margin: Double = 9) { self.silence = silence; self.patience = patience; self.margin = margin }

    /// - Parameters:
    ///   - level: 今の音の大きさ（dBFS。0 が最大）
    ///   - heardText: 書き起こしの途中経過が変わったか。静かな声を、音の大きさだけで切らないため
    public mutating func update(level: Double, heardText: Bool, time: Double) -> Decision {
        if started == nil { started = time }
        // 周りの音: 下がるときはすぐ、上がるときはゆっくり追う。
        let base = floor.map { level < $0 ? level : $0 + min(level - $0, 0.05) } ?? min(level, -45)
        floor = max(-80, base)
        if heardText || (level > (floor ?? -80) + margin && level > -50) {
            lastVoice = time
            if heardText { hasSpoken = true }
        }
        if hasSpoken, let last = lastVoice { return time - last >= silence ? .ended : .speaking }
        // 声らしい音だけで、まだ文字になっていない間は待つ。
        return time - (started ?? time) >= patience ? .nothingHeard : .waiting
    }
}

/// プレーヤーの状態（§5.3 の画面C）。
public struct PlayerModel: Equatable, Sendable {
    public enum State: Equatable, Sendable { case stopped, playing, paused, chapterEnded }
    /// 運び方に流すもの（§15.4.4）と、画面に出すもの
    public enum Event: Equatable, Sendable {
        case started, nearEnd, ended
        case cue(SpeechSegment.Key)
        case figure(String)
    }
    public enum AfterChapter: String, Sendable { case stop, `continue` }

    public private(set) var state = State.stopped
    public private(set) var time = 0.0
    public private(set) var table: CueTable
    public private(set) var duration: Double
    /// 章末の何秒前に、次の用意を始めるか（§5.4 の B-1）
    public var leadTime = 10.0
    private var current: SpeechSegment.Key?
    private var saidNearEnd = false
    private var hasStarted = false

    public init(table: CueTable, duration: Double? = nil) { self.table = table; self.duration = max(duration ?? 0, table.duration) }

    public mutating func play() -> [Event] {
        if state == .chapterEnded { seek(to: 0) }
        guard state != .playing else { return [] }
        state = .playing
        defer { hasStarted = true }
        return hasStarted ? [] : [.started]
    }
    public mutating func pause() { if state == .playing { state = .paused } }
    public mutating func seek(to t: Double) {
        time = min(duration, max(0, t))
        current = nil
        // 戻ったら、章末の合図をもう一度出せるようにする。
        saidNearEnd = saidNearEnd && time > duration - leadTime
        if state == .chapterEnded { state = .paused }
    }

    /// 再生の時計を進める。
    public mutating func advance(to t: Double) -> [Event] {
        guard state == .playing else { return [] }
        var events: [Event] = table.figures(after: time == 0 ? -1 : time, through: t).map(Event.figure)
        time = max(time, min(t, duration))
        if let cue = table.cue(at: time), cue.key != current { current = cue.key; events.append(.cue(cue.key)) }
        if !saidNearEnd, duration - time <= leadTime { saidNearEnd = true; events.append(.nearEnd) }
        return events
    }
    /// 音声が最後まで流れた。
    public mutating func finish() -> [Event] {
        guard state == .playing else { return [] }
        var events = saidNearEnd ? [] : [Event.nearEnd]
        saidNearEnd = true; time = duration; state = .chapterEnded; hasStarted = false
        events.append(.ended)
        return events
    }
    /// 今の区間（拾う対象）。
    public var currentKey: SpeechSegment.Key? { current ?? table.cue(at: time)?.key }
    /// 今出ている図。
    public var currentFigure: String? { table.figures.last { $0.time <= time }?.figure }
}
