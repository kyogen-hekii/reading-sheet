import Foundation
import RSFormat

/// 音声ファイルと本文の時刻の対応（`timing/<chapter_id>.json`。§8.4）。
public struct CueTable: Equatable, Sendable {
    public struct Cue: Equatable, Sendable {
        public var key: SpeechSegment.Key
        public var start: Double
        public var end: Double
        public init(key: SpeechSegment.Key, start: Double, end: Double) { self.key = key; self.start = start; self.end = end }
    }
    /// 図を出す位置（`anchor.seq/idx`。§8.5）
    public struct FigureAnchor: Equatable, Sendable {
        public var figure: String
        public var key: SpeechSegment.Key
        public init(figure: String, key: SpeechSegment.Key) { self.figure = figure; self.key = key }
    }

    public var chapterID: String
    /// 音声ファイル（配送の中のパス、またはローカルのファイル名）
    public var audio: String
    /// 始まりの早い順
    public private(set) var cues: [Cue]
    public private(set) var figures: [(figure: String, time: Double)]

    public init(chapterID: String, audio: String, cues: [Cue], figures: [FigureAnchor] = []) {
        self.chapterID = chapterID; self.audio = audio
        let sorted = cues.filter { $0.end > $0.start }.sorted { $0.start < $1.start }
        self.cues = sorted
        // 図の合図は、図の位置より前の最後の区間を読み終えたとき。読まれる区間が前に無ければ、初めから出す。
        self.figures = figures.map { f in
            (f.figure, sorted.filter { $0.key <= f.key }.map { $0.key == f.key ? $0.start : $0.end }.max() ?? 0)
        }.sorted { $0.1 < $1.1 }
    }

    public static func == (a: CueTable, b: CueTable) -> Bool {
        a.chapterID == b.chapterID && a.audio == b.audio && a.cues == b.cues
            && a.figures.map(\.figure) == b.figures.map(\.figure) && a.figures.map(\.time) == b.figures.map(\.time)
    }

    public var duration: Double { cues.last?.end ?? 0 }

    /// 今読んでいる区間。区間の間では、直前のもの。
    public func cue(at time: Double) -> Cue? {
        var low = 0, high = cues.count
        while low < high {
            let mid = (low + high) / 2
            if cues[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? cues[low - 1] : cues.first
    }
    public func start(of key: SpeechSegment.Key) -> Double? { cues.first { $0.key == key }?.start }

    /// `from` を過ぎてから `to` までの間に、出す図。
    public func figures(after from: Double, through to: Double) -> [String] {
        figures.filter { $0.time > from && $0.time <= to }.map(\.figure)
    }

    // MARK: timing.json

    public init(json: JSONValue, figures: [FigureAnchor] = []) throws {
        guard let chapter = json["chapter_id"]?.stringValue, let audio = json["audio"]?.stringValue, let segments = json["segments"]?.arrayValue else {
            throw CueError.malformed
        }
        let cues = try segments.map { s in
            guard let seq = s["seq"]?.intValue, let idx = s["idx"]?.intValue, let t0 = s["t0"]?.doubleValue, let t1 = s["t1"]?.doubleValue else { throw CueError.malformed }
            return Cue(key: .init(seq: seq, idx: idx), start: t0, end: t1)
        }
        self.init(chapterID: chapter, audio: audio, cues: cues, figures: figures)
    }
    public var json: JSONValue {
        ["chapter_id": .string(chapterID), "audio": .string(audio), "segments": .array(cues.map {
            ["seq": JSONValue($0.key.seq), "idx": JSONValue($0.key.idx), "t0": .double(rounded($0.start)), "t1": .double(rounded($0.end))]
        })]
    }
    private func rounded(_ t: Double) -> Double { (t * 1000).rounded() / 1000 }
}

public enum CueError: Error, Equatable { case malformed }

/// 端末内 TTS の書き出しから、時刻対応を作る（§8.4 の既定）。
///
/// 区間を 1 つずつ書き出し、できた音の長さを足していく。だから、マーカーが来ない音声でも区間の境は正確になる。
public struct CueBuilder: Sendable {
    public private(set) var cues: [CueTable.Cue] = []
    public private(set) var time = 0.0
    public init() {}

    /// - Parameter seconds: この区間の音の長さ（間は含まない）
    public mutating func add(_ segment: SpeechSegment, seconds: Double) {
        if let key = segment.key, seconds > 0 { cues.append(.init(key: key, start: time, end: time + seconds)) }
        time += seconds + segment.pause
    }
}
