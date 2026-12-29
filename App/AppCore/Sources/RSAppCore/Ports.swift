import Foundation
import RSFormat
import RSObjectsCore
import RSSpeechCore

// ほかのレーンの仕事とつなぐ口。合流のときに実装を渡すだけで済むよう、画面はここだけを見る。

// MARK: 問い（RSLLM・RKBible。レーン F）

public struct AskRequest: Sendable {
    public struct Options: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let deep = Options(rawValue: 1), wholeBook = Options(rawValue: 2), withoutImages = Options(rawValue: 4)
    }
    /// 録音中に打った番号付きの印（シートの上の点）
    public struct Mark: Equatable, Sendable {
        public var number: Int
        public var rid: String
        public var x: Double
        public var y: Double
        public init(number: Int, rid: String, x: Double, y: Double) { self.number = number; self.rid = rid; self.x = x; self.y = y }
    }
    public var card: UUID
    public var question: String
    public var target: AskCard.Target
    public var marks: [Mark]
    public var options: Options
    public init(card: UUID, question: String, target: AskCard.Target, marks: [Mark] = [], options: Options = []) {
        self.card = card; self.question = question; self.target = target; self.marks = marks; self.options = options
    }
}

public enum AskEvent: Equatable, Sendable {
    case delta(String)
    case done(cites: [String], model: String, xid: String, costUSD: Double?)
    /// 予算を超える。続けるには `send(confirmed:)` を呼び直す
    case needsConfirm(costUSD: Double)
    /// 待ち行列に入った（オフラインなど）
    case queued
    case failed(String)
}

public protocol AskService: Sendable {
    /// - Parameter confirmed: 予算を超えることを、ユーザーが承知したか
    func ask(_ request: AskRequest, state: SheetState, confirmed: Bool) -> AsyncStream<AskEvent>
}

/// LLM がつながるまでの代わり。問いは「送信待ち」としてシートに残り、失われない。
public struct OfflineAskService: AskService {
    public init() {}
    public func ask(_ request: AskRequest, state: SheetState, confirmed: Bool) -> AsyncStream<AskEvent> {
        AsyncStream { $0.yield(.queued); $0.finish() }
    }
}

// MARK: 清書・赤ペン・型（RKTypeset・RKBible。レーン F・H）

public enum JobEvent: Sendable {
    case progress(Double)
    case needsConfirm(costUSD: Double)
    /// 検証を通った版。版のファイルはプレビューの時点で書く（§7.7 の 5）
    case preview([Edition])
    case failed(String)
}

/// 清書などの 1 回の頼み。
public struct JobRequest: Equatable, Sendable, Identifiable {
    /// 運び方の事象（`job.preview.ready`）に載せる名前
    public var id: String
    public var kind: SheetScreen.JobKind
    public var scope: JobScope
    /// 必ず使う型（`kind` が `pattern` のとき）
    public var pattern: String?
    /// 急がないので、半額のまとめ処理でよい（§15.5 の WS4）
    public var batch: Bool
    public init(id: String = RSID.dated("job"), kind: SheetScreen.JobKind, scope: JobScope, pattern: String? = nil, batch: Bool = false) {
        self.id = id; self.kind = kind; self.scope = scope; self.pattern = pattern; self.batch = batch
    }
}

public protocol JobService: Sendable {
    /// 見込みの費用。分からなければ nil
    func estimate(_ request: JobRequest, state: SheetState) async -> Double?
    func run(_ request: JobRequest, state: SheetState, confirmed: Bool) -> AsyncStream<JobEvent>
}

public struct UnavailableJobs: JobService {
    public init() {}
    public func estimate(_ request: JobRequest, state: SheetState) async -> Double? { nil }
    public func run(_ request: JobRequest, state: SheetState, confirmed: Bool) -> AsyncStream<JobEvent> {
        AsyncStream { $0.yield(.failed("清書の機能はまだつながっていません")); $0.finish() }
    }
}

// MARK: 本（RKBooks。レーン G）

public struct BookChapter: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public init(id: String, title: String) { self.id = id; self.title = title }
}
public struct BookFigure: Equatable, Sendable, Identifiable {
    public var id: String
    /// `kocr://<book>/fig/<id>`
    public var uri: String
    public var caption: String
    public var image: URL
    public var key: SpeechSegment.Key?
    public init(id: String, uri: String, caption: String, image: URL, key: SpeechSegment.Key?) {
        self.id = id; self.uri = uri; self.caption = caption; self.image = image; self.key = key
    }
}
public struct BookChapterContent: Equatable, Sendable {
    public var blocks: [SpeechBlock]
    public var figures: [BookFigure]
    /// 本に付いている音声と時刻対応（あれば、端末内 TTS より優先する）
    public var audio: URL?
    public var timing: URL?
    public init(blocks: [SpeechBlock] = [], figures: [BookFigure] = [], audio: URL? = nil, timing: URL? = nil) {
        self.blocks = blocks; self.figures = figures; self.audio = audio; self.timing = timing
    }
}

/// 届いた本（画面D の「本」）。
public struct ShelfBook: Equatable, Sendable, Identifiable {
    public enum Arrival: Equatable, Sendable { case receiving, ready }
    public var id: String
    public var title: String
    public var arrival: Arrival
    public var arrivedAt: Date
    public init(id: String, title: String, arrival: Arrival = .ready, arrivedAt: Date) { self.id = id; self.title = title; self.arrival = arrival; self.arrivedAt = arrivedAt }
}

public protocol BookSource: Sendable {
    /// 届いた本と、受信中の本。新しい順
    func shelf() async -> [ShelfBook]
    func chapters(of bookID: String) async -> [BookChapter]
    func content(of bookID: String, chapter: String) async -> BookChapterContent?
}

public struct NoBooks: BookSource {
    public init() {}
    public func shelf() async -> [ShelfBook] { [] }
    public func chapters(of bookID: String) async -> [BookChapter] { [] }
    public func content(of bookID: String, chapter: String) async -> BookChapterContent? { nil }
}
