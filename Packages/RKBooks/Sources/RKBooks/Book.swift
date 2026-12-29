import Foundation
import RSFormat

/// 配送の目録 `delivery.json`（§8.2）。
public struct DeliveryManifest: Equatable, Sendable {
    public static let format = "kocr-note/1"
    public struct File: Equatable, Sendable {
        public var path: String
        /// 小文字の 16 進
        public var sha256: String
        public var bytes: Int
    }
    public var bookID: String
    public var version: Int
    public var generatedAt: String
    public var files: [File]

    /// `Schema.validate(kind: .delivery)` を通ったものを読む。
    init(json: JSONValue) throws(FieldError) {
        var r = try FieldReader(json)
        bookID = try r.string("book_id")
        version = try r.int("delivery_version")
        generatedAt = try r.string("generated_at")
        files = []
        for (i, item) in try r.array("files").enumerated() {
            var f = try FieldReader(item, at: "files[\(i)]")
            files.append(File(path: try f.string("path"), sha256: try f.string("sha256").lowercased(), bytes: try f.int("bytes")))
        }
    }

    public func file(_ path: String) -> File? { files.first { $0.path == path } }
}

/// 契約用の `book.json`（§8.3）。
public struct BookManifest: Equatable, Sendable {
    public struct Chapter: Equatable, Sendable {
        public var id: String
        public var index: Int
        public var title: String
        public var pages: ClosedRange<Int>
        public var markdown: String?
        public var audio: String?
        public var timing: String?
    }
    public struct Figure: Equatable, Sendable {
        public var id: String
        public var seq: Int
        public var order: Int
        public var chapterID: String
        public var caption: String
        /// 図の中の文字。本文には混ぜず、問いの文脈と索引にだけ使う（§8.5）
        public var internalText: String
        public var file: String
        public var width: Int
        public var height: Int
        /// 図が出てくる場所。再生がここを過ぎたら図トレイに出す
        public var anchor: BlockKey
    }
    public var bookID: String
    public var title: String
    public var authors: [String]
    public var sourceType: String
    public var language: String
    public var capture: ClosedRange<Int>
    /// `index` の順
    public var chapters: [Chapter]
    public var figures: [Figure]
    /// 読み上げの設定（`figure`・`note`）。中身は RKListen が読む
    public var tts: JSONObject

    /// `Schema.validate(kind: .book)` と、ページの範囲の検査を通ったものを読む。
    init(json: JSONValue) throws(FieldError) {
        var r = try FieldReader(json)
        bookID = try r.string("book_id")
        title = try r.string("title")
        authors = try r.strings("authors")
        sourceType = try r.string("source_type")
        language = try r.string("lang")
        var c = FieldReader(try r.object("capture"), at: "capture")
        capture = try Self.range(try c.int("first_seq"), try c.int("last_seq"), "capture")
        chapters = []
        for (i, item) in try r.array("chapters").enumerated() {
            var f = try FieldReader(item, at: "chapters[\(i)]")
            chapters.append(
                Chapter(
                    id: try f.string("chapter_id"), index: try f.int("index"), title: try f.optionalString("title") ?? "",
                    pages: try Self.range(try f.int("seq_start"), try f.int("seq_end"), "chapters[\(i)]"),
                    markdown: try f.optionalString("md"), audio: try f.optionalString("audio"), timing: try f.optionalString("timing")))
        }
        chapters.sort { $0.index < $1.index }
        figures = []
        for (i, item) in try r.array("figures").enumerated() {
            var f = try FieldReader(item, at: "figures[\(i)]")
            var a = FieldReader(try f.object("anchor"), at: "figures[\(i)].anchor")
            figures.append(
                Figure(
                    id: try f.string("fig_id"), seq: try f.int("seq"), order: try f.int("order"), chapterID: try f.string("chapter_id"),
                    caption: try f.optionalString("caption") ?? "", internalText: try f.optionalString("internal_text") ?? "",
                    file: try f.string("file"), width: try f.int("w"), height: try f.int("h"),
                    anchor: BlockKey(seq: try a.int("seq"), idx: try a.int("idx"))))
        }
        tts = r.optional("tts")?.objectValue ?? [:]
    }

    private static func range(_ first: Int, _ last: Int, _ path: String) throws(FieldError) -> ClosedRange<Int> {
        guard first <= last else { throw FieldError(path: path, message: "範囲の始まり（\(first)）が終わり（\(last)）より後にある") }
        return first...last
    }
}

/// `blocks.jsonl` の 1 行（§8.3）。
public struct Block: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case heading = "h"
        case paragraph = "p"
        case list, table
        case figure = "fig"
        case code, math, note, toc, index, remark
    }
    public var key: BlockKey
    public var kind: Kind
    /// 見出しの段（`h` だけ）
    public var level: Int?
    /// 章に入らないページ（表紙や目次など）では nil
    public var chapterID: String?
    /// ルビと判読不能の印を含む、起こしたままの文
    public var text: String
    public var sha256: String
    /// ノンブル
    public var printedPage: String?
    public var figureID: String?
    /// ページをまたいで続く部分。自分がその代表になる
    public var continuation: [BlockKey]

    init(json: JSONValue) throws(FieldError) {
        var r = try FieldReader(json)
        func count(_ value: Int, _ name: String) throws(FieldError) -> Int {
            guard value >= 0 else { throw FieldError(path: name, message: "0 以上でなければならない（\(value)）") }
            return value
        }
        key = BlockKey(seq: try count(try r.int("seq"), "seq"), idx: try count(try r.int("idx"), "idx"))
        let type = try r.string("type")
        guard let kind = Kind(rawValue: type) else {
            throw FieldError(path: "type", message: "\(Kind.allCases.map(\.rawValue).joined(separator: " / ")) のどれかでなければならない（\(type)）")
        }
        self.kind = kind
        level = try r.optionalInt("level")
        if kind == .heading, (level ?? 0) < 1 { throw FieldError(path: "level", message: "見出しには 1 以上の level が要る") }
        chapterID = try r.optionalString("chapter_id")
        guard let text = try r.required("text").stringValue else { throw FieldError(path: "text", message: "文字列でなければならない") }
        self.text = text
        sha256 = try r.string("sha256").lowercased()
        printedPage = try r.optionalString("printed_page")
        figureID = try r.optionalString("fig_id")
        continuation = []
        if let cont = r.optional("cont") {
            guard let items = cont.arrayValue else { throw FieldError(path: "cont", message: "配列でなければならない（\(cont.typeName)）") }
            for (i, item) in items.enumerated() {
                var c = try FieldReader(item, at: "cont[\(i)]")
                continuation.append(BlockKey(seq: try count(try c.int("seq"), "cont[\(i)].seq"), idx: try count(try c.int("idx"), "cont[\(i)].idx")))
            }
        }
    }
}

/// kocr の音声とブロックの時刻対応 `timing/<chapter_id>.json`（§8.4）。
public struct ChapterTiming: Equatable, Sendable {
    public struct Segment: Equatable, Sendable {
        public var key: BlockKey
        /// 秒
        public var start: Double
        public var end: Double
    }
    public var chapterID: String
    public var audio: String
    public var segments: [Segment]

    init(json: JSONValue) throws(FieldError) {
        var r = try FieldReader(json)
        chapterID = try r.string("chapter_id")
        audio = try r.string("audio")
        segments = []
        for (i, item) in try r.array("segments").enumerated() {
            var s = try FieldReader(item, at: "segments[\(i)]")
            let segment = Segment(key: BlockKey(seq: try s.int("seq"), idx: try s.int("idx")), start: try s.double("t0"), end: try s.double("t1"))
            guard segment.start >= segments.last?.end ?? 0, segment.start <= segment.end else {
                throw FieldError(path: "segments[\(i)]", message: "時刻が前の区間と重なるか、逆になっている")
            }
            segments.append(segment)
        }
    }
}
