import Foundation

// レイアウトの結果（DESIGN.md §3.4「ブロックの枠、グリフの並び、囲みの矩形、アンカー用の矩形」）。
// 座標は印刷の流れの左上が原点。リージョンの中の位置は `assembleRegion` が決める。

public struct GlyphRun: Codable, Equatable, Sendable {
    /// text / math / ruby / cite は本文の一部。num・sym・label・rel は番号や記号で、本文の範囲には入らない。
    public enum Kind: String, Codable, Sendable { case text, math, ruby, cite, num, sym, label, rel }
    public var kind: Kind
    public var text: String
    /// ルビの文字、または出典の URI。
    public var note: String?
    /// ブロックの表示の文字列の中の範囲（スカラ値）。番号や記号では空。
    public var start: Int, end: Int
    /// 左端とベースライン。
    public var x: Double, y: Double
    public var width: Double
    public var size: Double
    public var bold: Bool, underline: Bool, voice: Bool
    /// 1 文字ごとの、左端からの位置と範囲の始まり（`text` だけ）。
    public var offsets: [Double], starts: [Int]
}

public struct TextLine: Codable, Equatable, Sendable {
    public var frame: Rect
    public var baseline: Double
    public var start: Int, end: Int
    public var runs: [GlyphRun]
}

public struct BlockFrame: Codable, Equatable, Sendable {
    public var bid: String
    /// ブロックの種類。要素は `cases.items` のように書く。
    public var kind: String
    public var parent: String?
    public var sid: String
    public var frame: Rect
    /// 図の枠（図を持つブロック・要素だけ）。手書きの `u`・`v` はこの枠に対する比率。
    public var figure: Rect?
    public var figureRef: String?
    /// 表示の文字列。`text` アンカーの `r` はこの上の範囲。欄が複数ある要素は改行でつなぐ。
    public var text: String
    public var lines: [TextLine]
    /// 番号・行頭記号・大小の記号など。
    public var marks: [GlyphRun]
}

public struct SectionFrame: Codable, Equatable, Sendable {
    public var sid: String
    public var frame: Rect
    public var head: BlockFrame?
}

public struct InsertFrame: Codable, Equatable, Sendable {
    public var iid: String, kind: Insert.Kind, ref: String?, after: String?, frame: Rect
}

/// 線と枠。
public struct Shape: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// 枠。`word` は重要語の囲み、`frame` はブロックの枠、`badge` は番号の枠、`slot` は手描きの空枠（破線）。
        case word, frame, badge, slot
        /// 線。`points` を順に結ぶ。
        case underline, rule, dashed, arrow, bracket, leader
    }
    public var kind: Kind
    public var bid: String?
    public var rect: Rect
    public var points: [Point]
    public var line: Double
}

public struct RegionLayout: Codable, Equatable, Sendable {
    public static let engine = "rk-layout/1"
    public var engine: String
    public var eid: String, rid: String
    public var width: Double, height: Double
    public var sections: [SectionFrame]
    /// 読む順。親は子より先。
    public var blocks: [BlockFrame]
    public var inserts: [InsertFrame]
    public var shapes: [Shape]
    public var issues: [Issue]

    public func block(_ bid: String) -> BlockFrame? { blocks.first { $0.bid == bid } }

    /// `text` アンカーの基準: 範囲の先頭の文字の矩形（§4.8）。
    public func textRect(_ bid: String, at index: Int) -> Rect? { block(bid)?.textRect(at: index) }
}

public extension BlockFrame {
    func textRect(at index: Int) -> Rect? {
        for l in lines where index >= l.start && index < l.end {
            for r in l.runs where index >= r.start && index < r.end {
                guard let n = r.starts.lastIndex(where: { $0 <= index }) else { return Rect(r.x, l.frame.y, r.width, l.frame.h) }
                let right = n + 1 < r.offsets.count ? r.offsets[n + 1] : r.width
                return Rect(r.x + r.offsets[n], l.frame.y, right - r.offsets[n], l.frame.h)
            }
        }
        return nil
    }
}

// MARK: - 入力

/// 流れへの差し込み（op `ed.insert`。§4.5）。
public struct Insert: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case qa, space, obj }
    public var iid: String, after: String?, kind: Kind, ref: String?, h: Double?
    /// 同じ場所に複数入ったときの順番に使う。
    public var hlc: String
    public init(iid: String, after: String?, kind: Kind, ref: String? = nil, h: Double? = nil, hlc: String = "") {
        self.iid = iid; self.after = after; self.kind = kind; self.ref = ref; self.h = h; self.hlc = hlc
    }
}

/// 微調整（op `ed.override`。§4.5）。ブロックごとに 1 つ。
public struct Override: Codable, Equatable, Sendable {
    public var bid: String
    public var size: FigSize?, side: FigSide?, wrap: Bool?
    /// ブロックの前の間隔に足す量。前のブロックに重なるほどは詰めない。
    public var dy: Double?
    /// `space`・`figslot` の高さ。
    public var h: Double?
    public init(bid: String, size: FigSize? = nil, side: FigSide? = nil, wrap: Bool? = nil, dy: Double? = nil, h: Double? = nil) {
        self.bid = bid; self.size = size; self.side = side; self.wrap = wrap; self.dy = dy; self.h = h
    }
}

/// レイアウトが外から受け取る寸法。§3.4 の引数には無いので、省略できる引数として足した。
public struct LayoutResources: Sendable {
    /// 図は元の画像の大きさ（比率だけを使う）。カードは描いたときの大きさ。キーは `obj:…`・`kocr://…`。
    public var sizes: [String: Size]
    public var metrics: any TextMetrics
    public init(sizes: [String: Size] = [:], metrics: any TextMetrics = FixedMetrics()) { self.sizes = sizes; self.metrics = metrics }
}
