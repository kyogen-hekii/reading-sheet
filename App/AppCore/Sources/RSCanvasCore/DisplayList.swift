import Foundation
import RSFormat

/// 描くものの色。明るい紙と暗い紙で、層ごとに描き分ける（§3.6 の「暗い紙」）。
public enum Paint: Hashable, Sendable {
    case text, secondary, accent, voice, rule
    case cardFill, pickFill, noteFill, wordFill, placeholder, link
    /// ユーザーが選んだ色
    case custom(RGBA)

    public struct RGBA: Hashable, Sendable {
        public var r: Double, g: Double, b: Double, a: Double
        public init(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) { self.r = r; self.g = g; self.b = b; self.a = a }
        /// `[r,g,b,a]`（0〜1）
        public init?(_ v: [Double]) {
            guard v.count >= 3 else { return nil }
            self.init(v[0], v[1], v[2], v.count > 3 ? v[3] : 1)
        }
        /// 相対輝度（WCAG）。S2 の「コントラスト比 4.5 以上」の確認に使う。
        public var luminance: Double {
            func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        public func contrast(with o: RGBA) -> Double { (max(luminance, o.luminance) + 0.05) / (min(luminance, o.luminance) + 0.05) }
    }
}

/// 紙の配色。見た目の較正（M6）までは仮の値。
public enum PaperTone: String, Sendable, CaseIterable {
    case light, dark

    public var paper: Paint.RGBA { self == .light ? .init(1, 1, 1) : .init(0.11, 0.11, 0.12) }

    public func color(_ paint: Paint) -> Paint.RGBA {
        let light = self == .light
        switch paint {
        case .text: return light ? .init(0.08, 0.08, 0.1) : .init(0.93, 0.93, 0.94)
        case .secondary: return light ? .init(0.4, 0.4, 0.44) : .init(0.65, 0.65, 0.69)
        case .accent: return light ? .init(0.75, 0.12, 0.12) : .init(1, 0.5, 0.47)
        case .voice: return light ? .init(0.16, 0.3, 0.52) : .init(0.62, 0.77, 1)
        case .rule: return light ? .init(0.25, 0.25, 0.28) : .init(0.72, 0.72, 0.76)
        case .cardFill: return light ? .init(0.96, 0.97, 0.99) : .init(0.16, 0.17, 0.2)
        case .pickFill: return light ? .init(0.99, 0.97, 0.91) : .init(0.21, 0.19, 0.14)
        case .noteFill: return light ? .init(0.97, 0.97, 0.95) : .init(0.18, 0.18, 0.17)
        case .wordFill: return light ? .init(0.25, 0.25, 0.28, 0.05) : .init(1, 1, 1, 0.07)
        case .placeholder: return light ? .init(0.82, 0.82, 0.85) : .init(0.34, 0.34, 0.37)
        case .link: return light ? .init(0.05, 0.36, 0.75) : .init(0.5, 0.74, 1)
        case .custom(let c): return c
        }
    }
}

/// 続けて置く文字のひとかたまり。
public struct GlyphSpan: Equatable, Sendable {
    /// 意味ズーム（§5.1.3）で、大きく描き直すか、灰色の線に置き換えるか
    public enum Emphasis: Sendable { case heading, keyword, body }
    public enum Kind: Sendable { case text, math }

    public var kind: Kind
    public var text: String
    /// ベースラインの左端
    public var origin: Point2D
    public var width: Double
    public var size: Double
    public var isBold: Bool
    public var paint: Paint
    public var emphasis: Emphasis
    /// 文字ごとの左端からの位置と、`text` の中の始まり（スカラ値の番号）。あればこの位置に置く（組版の結果と見た目をそろえる）
    public var offsets: [Double]
    public var starts: [Int]

    public init(
        kind: Kind = .text, text: String, origin: Point2D, width: Double, size: Double, isBold: Bool = false, paint: Paint = .text,
        emphasis: Emphasis = .body, offsets: [Double] = [], starts: [Int] = []
    ) {
        self.kind = kind; self.text = text; self.origin = origin; self.width = width; self.size = size; self.isBold = isBold
        self.paint = paint; self.emphasis = emphasis; self.offsets = offsets; self.starts = starts
    }
}

/// 描くもの 1 つ。画面のタイルも、PDF・PNG の書き出しも、同じ一覧から描く。
public enum DisplayItem: Equatable, Sendable {
    case fill(Rect2D, radius: Double, Paint)
    case stroke(Rect2D, radius: Double, width: Double, dash: [Double], Paint)
    case line([Point2D], width: Double, dash: [Double], arrow: Bool, Paint)
    case glyphs(GlyphSpan)
    /// `asset` は sha256。`crop` は元の画像の中の範囲（0〜1）。`rotation` は度
    case image(asset: String, Rect2D, crop: Rect2D?, rotation: Double)
    /// SVG のパス（§4.7 の `fill`）。座標は `origin` からの相対
    case path(svg: String, origin: Point2D, bounds: Rect2D, Paint)
    /// PDF のページ（§4.12）
    case pdfPage(source: String, index: Int, Rect2D)

    /// 描く範囲。線の太さとはみ出しを含む。
    public var bounds: Rect2D {
        switch self {
        case .fill(let r, _, _): return r
        case .stroke(let r, _, let width, _, _): return r.insetBy(-width)
        case .line(let p, let width, _, let arrow, _):
            return (Rect2D(enclosing: p) ?? Rect2D(0, 0, 0, 0)).insetBy(-(width + (arrow ? 6 : 1)))
        case .glyphs(let g): return Rect2D(g.origin.x - g.size * 0.2, g.origin.y - g.size * 1.2, g.width + g.size * 0.4, g.size * 1.7)
        case .image(_, let r, _, let rotation):
            return rotation == 0 ? r : Affine2D.about(r.center, .rotation(rotation * .pi / 180)).bounds(of: r)
        case .path(_, _, let bounds, _): return bounds
        case .pdfPage(_, _, let r): return r
        }
    }

    public func offsetBy(_ d: Point2D) -> DisplayItem {
        switch self {
        case .fill(let r, let radius, let p): return .fill(r.offsetBy(d), radius: radius, p)
        case .stroke(let r, let radius, let w, let dash, let p): return .stroke(r.offsetBy(d), radius: radius, width: w, dash: dash, p)
        case .line(let pts, let w, let dash, let arrow, let p): return .line(pts.map { $0 + d }, width: w, dash: dash, arrow: arrow, p)
        case .glyphs(var g): g.origin = g.origin + d; return .glyphs(g)
        case .image(let a, let r, let c, let rot): return .image(asset: a, r.offsetBy(d), crop: c, rotation: rot)
        case .path(let s, let o, let b, let p): return .path(svg: s, origin: o + d, bounds: b.offsetBy(d), p)
        case .pdfPage(let s, let i, let r): return .pdfPage(source: s, index: i, r.offsetBy(d))
        }
    }
}

/// リージョン 1 つの、インク以外の 3 つの層（§3.6 の層 1・3・5）。
public struct PlaneList: Equatable, Sendable {
    /// 層 1 ObjectPlane: 図・画像・カードの地・塗り
    public var under: [DisplayItem]
    /// 層 3 GlyphPlane: 文字・囲みの枠線・罫線
    public var glyph: [DisplayItem]
    /// 層 5 OverlayPlane: テープなど。書き出しにも出すもの
    public var overlay: [DisplayItem]

    public init(under: [DisplayItem] = [], glyph: [DisplayItem] = [], overlay: [DisplayItem] = []) {
        self.under = under; self.glyph = glyph; self.overlay = overlay
    }
    public static func + (a: PlaneList, b: PlaneList) -> PlaneList {
        PlaneList(under: a.under + b.under, glyph: a.glyph + b.glyph, overlay: a.overlay + b.overlay)
    }
    public func offsetBy(_ d: Point2D) -> PlaneList {
        PlaneList(under: under.map { $0.offsetBy(d) }, glyph: glyph.map { $0.offsetBy(d) }, overlay: overlay.map { $0.offsetBy(d) })
    }
}

/// 意味ズーム（§5.1.3）: 本文を読めない倍率では、文字の層を、見出しと重要語と灰色の線に置き換える。
public enum SemanticZoom {
    /// - Parameter scale: 画面の倍率
    public static func reduce(_ glyph: [DisplayItem], scale: Double, legible: Double = ZoomModel.legibleSize) -> [DisplayItem] {
        let minimum = legible / scale
        var bars: [DisplayItem] = [], labels: [DisplayItem] = [], taken: [Rect2D] = []
        var spans: [GlyphSpan] = []
        for item in glyph {
            if case .glyphs(let g) = item { spans.append(g) } else { bars.append(item) }
        }
        // 見出しを先に、次に重要語を置く。大きくした文字どうしが重なるものは、線のまま残す。
        for level in [GlyphSpan.Emphasis.heading, .keyword] {
            for g in spans where g.emphasis == level && g.kind == .text {
                let size = max(g.size, minimum), k = size / g.size
                // 大きくした章題が、リージョンの上端（y = 0）で切れないように下げる。
                let y = max(g.origin.y, size)
                let box = Rect2D(g.origin.x, y - size, g.width * k, size * 1.2)
                guard !taken.contains(where: { $0.intersects(box) }) else { bars.append(bar(g)); continue }
                taken.append(box)
                var big = g
                big.origin.y = y; big.size = size; big.width = g.width * k; big.offsets = g.offsets.map { $0 * k }
                labels.append(.glyphs(big))
            }
        }
        for g in spans where g.emphasis == .body || g.kind == .math {
            let b = bar(g)
            if !taken.contains(where: { $0.intersects(b.bounds) }) { bars.append(b) }
        }
        return bars + labels
    }

    private static func bar(_ g: GlyphSpan) -> DisplayItem {
        .fill(Rect2D(g.origin.x, g.origin.y - g.size * 0.55, g.width, g.size * 0.4), radius: g.size * 0.15, .placeholder)
    }
}
