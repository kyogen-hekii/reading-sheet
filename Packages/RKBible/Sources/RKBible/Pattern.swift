import Foundation
import RKTypeset

// rs-pattern/1 — 型（DESIGN.md §7.4）。
// 初期在庫（塾プリント）から来た型も、シートから昇格した型も同じ形で、違うのは `origin.kind` だけ。

public struct Pattern: Codable, Equatable, Sendable {
    public enum Level: String, Codable, Sendable { case block, section, region }
    public enum Status: String, Codable, Sendable { case candidate, active, paused, retired, rejected, withdrawn }
    /// オフラインで作った型の「整え」（§7.5）。
    public enum Tidy: String, Codable, Sendable { case pending, done }

    public var format: String
    public var id: String, name: String
    public var level: Level, rev: Int, status: Status
    public var origin: Origin
    public var description: String
    /// 要素 E1〜E12（§7.2）。
    public var elements: [String]
    public var skeleton: String, example: String?
    public var when: When
    public var stats: Stats
    public var parents: [String]
    public var supersededBy: String?
    public var tidy: Tidy?
    public var changelog: [Change]

    public static let formatID = "rs-pattern/1"

    public struct When: Codable, Equatable, Sendable {
        /// 空なら制限なし。
        public var bookTypes: [String], lapKinds: [String]
        public var signals: [String], note: String?
        public init(bookTypes: [String] = [], lapKinds: [String] = [], signals: [String] = [], note: String? = nil) {
            self.bookTypes = bookTypes; self.lapKinds = lapKinds; self.signals = signals; self.note = note
        }
    }
    public struct Stats: Codable, Equatable, Sendable {
        public var offered = 0, used = 0, adopted = 0, akapenMarks = 0, lastUsedAt: String?
        public init() {}
    }
    /// 版ごとの理由（誰が・なぜ・どの提案やケースから）。
    public struct Change: Codable, Equatable, Sendable {
        public var rev: Int, at: String, by: String, reason: String, proposal: String?, cases: [String]?
        public init(rev: Int, at: String, by: String, reason: String, proposal: String? = nil, cases: [String]? = nil) {
            self.rev = rev; self.at = at; self.by = by; self.reason = reason; self.proposal = proposal; self.cases = cases
        }
    }
}

/// 型の出所。
public enum Origin: Equatable, Sendable {
    /// 塾プリントの実物（初期在庫）。矩形・ハッシュ・登録の日時は、候補のうちはまだ無い。
    /// 矩形は、ページの左上を原点とする `[x, y, w, h]`（pt、y は下向き）。ページの寸法はページごとに違う。
    public struct Handout: Codable, Equatable, Sendable {
        public var doc: String, docSha256: String?, page: Int, bbox: Rect?, uri: String
        public var candidateId: String, registeredAt: String?, registeredBy: String?
        /// 1 つの矩形に収まらない分。`doc`・`page`・`bbox` が主たる 1 か所で、残りをここに並べる。
        public var more: [Place]?
    }
    /// 実物のほかの 1 か所。
    public struct Place: Codable, Equatable, Sendable {
        public enum Relation: String, Codable, Sendable {
            /// 主たる矩形の続き（型の構成が次のページへまたがる）。
            case continuation
            /// 同じ型の、もう 1 つの実例。
            case instance
        }
        public var relation: Relation
        public var doc: String, docSha256: String, page: Int, bbox: Rect, uri: String
    }
    /// 実物の 1 か所を指す URI（§4.3）。
    public static func handoutURI(doc: String, page: Int, bbox: Rect?) -> String {
        func n(_ v: Double) -> String { Int(exactly: v).map(String.init) ?? "\(v)" }
        return "rs://origin/\(doc)#page=\(page)" + (bbox.map { "&bbox=\(n($0.x)),\(n($0.y)),\(n($0.w)),\(n($0.h))" } ?? "")
    }
    /// 自分のシートの部分（昇格）。
    public struct Sheet: Codable, Equatable, Sendable {
        public var bookId: String, bookTitle: String, sheetId: String, lap: Int, lapKind: String
        /// 版の無い 1 周目の部分なら `eid` は無い。
        public var rid: String, eid: String?
        public var bids: [String], sids: [String], oids: [String]
        /// 複合ブロックの一部だけを囲んだとき、囲んだ要素（§7.5 の手順 1）。
        public var focus: [String]?
        public var bbox: Rect, uri: String
        public var nominatedAt: String, nominatedBy: String
    }
    case handout(Handout)
    case sheet(Sheet)
}

extension Origin: Codable {
    private enum K: String, CodingKey { case kind }
    public init(from d: Decoder) throws {
        switch try d.container(keyedBy: K.self).decode(String.self, forKey: .kind) {
        case "handout": self = .handout(try Handout(from: d))
        case "sheet": self = .sheet(try Sheet(from: d))
        case let k: throw Issue("origin.kind", "知らない出所の種類「\(k)」")
        }
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        switch self {
        case .handout(let h): try c.encode("handout", forKey: .kind); try h.encode(to: e)
        case .sheet(let s): try c.encode("sheet", forKey: .kind); try s.encode(to: e)
        }
    }
}

/// 適用の記録（`applications/<device_id>.jsonl` の 1 行）。
public struct Application: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable { case auto, explicit }
    public enum Outcome: String, Codable, Sendable { case adopted, discarded, edited }
    public var at: String, patternId: String, rev: Int
    public var sheetId: String, rid: String, eid: String, sid: String
    public var mode: Mode, outcome: Outcome, akapenCase: String?
}

/// 型のファイルの読み書き（キーは snake_case）。骨格はブロックの形を使うので `RSJSON` で読み書きする。
public enum PatternJSON {
    public static func decode<T: Decodable>(_ t: T.Type, _ data: Data) throws -> T {
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(t, from: data)
    }
    public static func encode<T: Encodable>(_ v: T, pretty: Bool = true) throws -> Data {
        let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = pretty ? [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted] : [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(v)
    }
}

public extension Pattern {
    static let elementIDs = Set((1...12).map { "E\($0)" })
    static let lapKinds: Set<String> = ["pass", "deepen", "reharvest"]

    static func isID(_ s: String) -> Bool {
        let p = s.split(separator: "-", omittingEmptySubsequences: false)
        return p.count == 3 && p[0] == "pt" && p[1].utf8.count == 8 && p[1].utf8.allSatisfy { (48...57).contains($0) }
            && p[2].utf8.count == 4 && p[2].utf8.allSatisfy { (48...57).contains($0) || (97...122).contains($0) }
    }

    /// 1 つのファイルの中だけで分かる問題。
    func problems() -> [Issue] {
        var out: [Issue] = []
        func bad(_ code: String, _ m: String) { out.append(Issue(code, "型 \(id): \(m)")) }
        if format != Self.formatID { bad("format", "形式が \(Self.formatID) ではない") }
        if !Self.isID(id) { bad("pattern.id", "id は pt-<yyyymmdd>-<4桁> で書く") }
        if name.isEmpty { bad("pattern.name", "名前が空") }
        for e in elements where !Self.elementIDs.contains(e) { bad("pattern.elements", "知らない要素「\(e)」") }
        for k in when.lapKinds where !Self.lapKinds.contains(k) { bad("pattern.lap_kinds", "知らない周回の種類「\(k)」") }
        if rev < 1 || changelog.map(\.rev) != Array(1...max(1, rev)) { bad("pattern.changelog", "changelog は 1 から rev（\(rev)）まで、版ごとに 1 つ要る") }
        if supersededBy != nil && status != .retired { bad("pattern.superseded_by", "後継を指せるのは引退した型だけ") }
        switch origin {
        case .handout(let h):
            for (doc, page, bbox, uri) in [(h.doc, h.page, h.bbox, h.uri)] + (h.more ?? []).map({ ($0.doc, $0.page, Optional($0.bbox), $0.uri) }) {
                if uri != Origin.handoutURI(doc: doc, page: page, bbox: bbox) { bad("origin.uri", "uri が doc・page・bbox と合わない") }
                if page < 1 { bad("origin.page", "ページは 1 から数える") }
                if let b = bbox, b.x < 0 || b.y < 0 || b.w <= 0 || b.h <= 0 { bad("origin.bbox", "矩形がページの外か、大きさが無い") }
            }
            if status == .withdrawn { bad("pattern.status", "withdrawn は、昇格した型の指名を取り消したときだけ") }
            if status != .candidate && status != .rejected && (h.bbox == nil || h.docSha256 == nil || h.registeredAt == nil || h.registeredBy == nil) {
                bad("origin.handout", "登録した型には、出所の矩形・PDF のハッシュ・登録の日時と端末が要る")
            }
        case .sheet(let s):
            if status == .candidate || status == .rejected { bad("pattern.status", "\(status.rawValue) は初期在庫だけの状態") }
            if !Self.lapKinds.contains(s.lapKind) { bad("origin.lap_kind", "知らない周回の種類「\(s.lapKind)」") }
            if !s.uri.hasPrefix("rs://sheet/\(s.sheetId)/r/\(s.rid)") { bad("origin.uri", "uri が sheet_id・rid と合わない") }
            if s.bids.isEmpty && s.sids.isEmpty && s.oids.isEmpty { bad("origin.empty", "出所の部分（bids・sids・oids）が空") }
        }
        return out
    }
}
