import Foundation
import RSFormat

/// 検証で見つかった問題 1 件。人に見せる文だけでなく、どの検査に、どこで、なぜ落ちたかを別々の項目で持つ。
public struct DeliveryProblem: Error, Equatable, Sendable, CustomStringConvertible {
    /// 契約（§8.2〜§8.4）の検査の項目。値は notectl と共通で、変えない。
    public enum Check: String, CaseIterable, Sendable {
        // 目録
        /// delivery.json がある（最後に書かれるので、無ければ受信中）
        case manifestExists = "manifest.exists"
        case manifestJSON = "manifest.json"
        /// 知っている大版（kocr-note/1）である
        case manifestFormat = "manifest.format"
        case manifestShape = "manifest.shape"
        /// book_id が短い ASCII で、フォルダの名前と同じである
        case manifestBookID = "manifest.book_id"
        /// 同じファイルが 2 度載っていない。delivery.json 自身は載せない
        case manifestDuplicate = "manifest.duplicate"
        /// book.json と blocks.jsonl が載っている
        case manifestRequired = "manifest.required"
        /// 最終受入（G5）の後に配送されている（§8.1）
        case manifestGate = "manifest.gate"
        /// 変更の一覧が、実際のブロックと図に合う
        case manifestChanges = "manifest.changes"
        // ファイル
        case fileExists = "file.exists"
        case fileSize = "file.size"
        case fileHash = "file.hash"
        /// 目録に無いファイルが置かれていない
        case fileListed = "file.listed"
        // book.json
        case bookJSON = "book.json"
        case bookShape = "book.shape"
        case bookID = "book.book_id"
        /// 章の ID・順番・ページの範囲
        case bookChapter = "book.chapter"
        /// 図の ID・章・アンカー
        case bookFigure = "book.figure"
        /// 章と図が指すファイルが、目録に載っている
        case bookFile = "book.file"
        // blocks.jsonl
        case blockJSON = "block.json"
        case blockShape = "block.shape"
        /// `seq-idx` が重ならない
        case blockKey = "block.key"
        case blockOrder = "block.order"
        /// `sha256` が `text` と合う
        case blockHash = "block.hash"
        case blockChapter = "block.chapter"
        case blockFigure = "block.figure"
        case blockContinuation = "block.cont"
        // 任意のファイル
        case timing = "timing"
    }

    public enum Severity: String, Sendable {
        /// 取り込まない
        case error
        /// まだ届いていない。揃えば解消する
        case waiting
        /// 取り込めるが、知らせる
        case warning
    }

    public var check: Check
    public var severity: Severity
    /// 配送フォルダの中の相対パス
    public var file: String?
    /// `blocks.jsonl` の行番号（1 から）
    public var line: Int?
    /// JSON の中の場所。`files[2].sha256` の形
    public var path: String?
    public var expected: String?
    public var actual: String?
    public var message: String

    public init(
        _ check: Check, _ severity: Severity = .error, file: String? = nil, line: Int? = nil, path: String? = nil, expected: String? = nil,
        actual: String? = nil, _ message: String
    ) {
        self.check = check; self.severity = severity; self.file = file; self.line = line
        self.path = path; self.expected = expected; self.actual = actual; self.message = message
    }

    public var description: String {
        var place = file ?? ""
        if let line { place += ":\(line)" }
        if let path, !path.isEmpty { place += (place.isEmpty ? "" : " ") + path }
        return "[\(check.rawValue)] " + (place.isEmpty ? "" : place + ": ") + message
    }

    public var json: JSONValue {
        var o: JSONObject = ["check": .string(check.rawValue), "severity": .string(severity.rawValue)]
        o.put("file", file.map(JSONValue.string))
        o.put("line", line.map { JSONValue($0) })
        o.put("path", path.map(JSONValue.string))
        o.put("expected", expected.map(JSONValue.string))
        o.put("actual", actual.map(JSONValue.string))
        o["message"] = .string(message)
        return .object(o)
    }
}

/// 配送の検証の結果（§3.4・§8.2）。
public struct DeliveryReport: Equatable, Sendable {
    public enum Status: String, Sendable {
        /// すべて揃い、契約に合う。取り込める
        case complete
        /// まだ届いていないファイルがある。揃い次第、取り込む
        case receiving
        /// 契約に合わない。取り込まず、知らせる
        case invalid
    }
    public var manifest: DeliveryManifest?
    public var problems: [DeliveryProblem]
    /// 同じ検査の問題が多すぎて省いた件数
    public var omitted = 0

    public var status: Status {
        if problems.contains(where: { $0.severity == .error }) { return .invalid }
        return problems.contains { $0.severity == .waiting } ? .receiving : .complete
    }
    /// まだ届いていないファイル
    public var missing: [String] { problems.filter { $0.severity == .waiting }.compactMap(\.file) }
    /// 目録と、大きさかハッシュが合わないファイル
    public var hashMismatch: [String] { problems.filter { $0.check == .fileHash || $0.check == .fileSize }.compactMap(\.file) }

    /// 画面やログ、kocr への報告に渡す形。`notectl delivery check --json` と同じ。
    public var json: JSONValue {
        var o: JSONObject = ["status": .string(status.rawValue)]
        o.put("book_id", (manifest?.bookID).map(JSONValue.string))
        o.put("delivery_version", (manifest?.version).map { JSONValue($0) })
        o["missing"] = JSONValue(strings: missing)
        o["hash_mismatch"] = JSONValue(strings: hashMismatch)
        o["problems"] = .array(problems.map(\.json))
        o["omitted"] = JSONValue(omitted)
        return .object(o)
    }
}
