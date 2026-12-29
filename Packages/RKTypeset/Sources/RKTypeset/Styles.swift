import Foundation

/// 組版スタイル（rs-styles/1。DESIGN.md §7.10）。
/// 数値はすべて仮の値。実物との見比べ（M6 の較正）で確定する。
public struct Styles: Codable, Equatable, Sendable {
    public struct Font: Codable, Equatable, Sendable {
        public var family: String, size: Double, bold: Bool
        /// 行送り（文字の大きさに対する倍率）。
        public var leading: Double
    }
    public struct Page: Codable, Equatable, Sendable { public var width, marginLeft, marginRight: Double }
    public struct Text: Codable, Equatable, Sendable {
        public var body, title, boxed, circled, paren, black, caption, label: Font
        /// ルビと出典の印の大きさ（親の文字に対する倍率）。
        public var rubyScale, citeScale: Double
    }
    public struct Gap: Codable, Equatable, Sendable {
        public var section, block, heading, lead, figure, item: Double
    }
    public struct Frame: Codable, Equatable, Sendable { public var line, padX, padY: Double }
    public struct Frames: Codable, Equatable, Sendable { public var word, title, num, formula, callout, problem: Frame }
    public struct Indent: Codable, Equatable, Sendable {
        /// 行頭記号・番号と文のあいだ。
        public var symbolGap: Double
        public var paren, black, formula, nested: Double
    }
    public struct Figure: Codable, Equatable, Sendable {
        /// 段の幅に対する比率。
        public var s, m, l, full: Double
        public var maxHeight: Double
        /// 大きさの分からない図の、高さ ÷ 幅。
        public var fallbackAspect: Double
        public var captionGap: Double
        /// 回り込む文とのあいだ。
        public var gutter: Double
        /// 図の横に文を流す最小の幅（本文の文字数）。これより狭ければ図の下から始める。
        public var minWrapChars: Double
    }
    public struct Composite: Codable, Equatable, Sendable {
        /// 図の列のあいだ。大小の記号もここに入る。
        public var gutter: Double
        /// 比較表の行見出しの幅（段の幅に対する比率）。
        public var rowHead: Double
        public var cellPad: Double
        /// 場合分けの右の図の幅（段の幅に対する比率）。1 なら文の下に置く。
        public var caseFigure: Double
        /// 連続図の 1 コマの最小の幅。入らなければ段を折り返す。
        public var minFrame: Double
        /// 複合ブロックの中の図の最大の幅（段の幅に対する比率）。論証に要る大きさにとどめる（E4）。
        public var maxFigure: Double
        public var arrowHeight, bracketHeight: Double
        /// 2 つの図をつなぐ線の長さ。
        public var linkLength: Double
    }
    public struct Region: Codable, Equatable, Sendable {
        /// リージョンのあいだ（§4.11）。
        public var gap: Double
        public var bandGap, itemGap, chipPadX, chipPadY: Double
        public var badge: Double
        /// 文の拾いを見せる行数の上限（§4.11 で 3）。
        public var passageLines: Int
        public var freeMin: Double
    }
    public struct Colors: Codable, Equatable, Sendable { public var print, accent, voice: String }

    public var format: String
    public var page: Page, text: Text, gap: Gap, frame: Frames, indent: Indent
    public var figure: Figure, composite: Composite, region: Region, color: Colors
    /// 箇条の頭。`paren` は (1)(2)…（実物 H2 p.5）、`bullet` は「・」。
    public var listMarker: String
    /// 大きさの分からない保全対象の高さ。
    public var keepFallback: Double

    public static let formatID = "rs-styles/1"

    public static let provisional: Styles = {
        func f(_ size: Double, _ leading: Double = 1.7, bold: Bool = false) -> Font {
            Font(family: "Hiragino Mincho ProN", size: size, bold: bold, leading: leading)
        }
        return Styles(
            format: formatID,
            page: Page(width: 595, marginLeft: 28, marginRight: 28),
            text: Text(body: f(9.5), title: f(14, 1.4, bold: true), boxed: f(12, 1.5, bold: true), circled: f(10.5, 1.6, bold: true),
                       paren: f(9.5, 1.7, bold: true), black: f(9.5, 1.7, bold: true), caption: f(8, 1.5), label: f(9.5, 1.7, bold: true),
                       rubyScale: 0.5, citeScale: 0.6),
            gap: Gap(section: 18, block: 5, heading: 9, lead: 3, figure: 8, item: 5),
            frame: Frames(word: Frame(line: 0.6, padX: 1.5, padY: 0.5), title: Frame(line: 1, padX: 10, padY: 5), num: Frame(line: 0.8, padX: 3, padY: 0.5),
                          formula: Frame(line: 0.8, padX: 8, padY: 5), callout: Frame(line: 0.8, padX: 8, padY: 5), problem: Frame(line: 0.6, padX: 8, padY: 6)),
            indent: Indent(symbolGap: 4, paren: 9.5, black: 9.5, formula: 19, nested: 12),
            figure: Figure(s: 0.28, m: 0.42, l: 0.62, full: 1, maxHeight: 420, fallbackAspect: 0.75, captionGap: 3, gutter: 12, minWrapChars: 10),
            composite: Composite(gutter: 16, rowHead: 0.2, cellPad: 4, caseFigure: 0.28, minFrame: 110, maxFigure: 0.34, arrowHeight: 16, bracketHeight: 8, linkLength: 48),
            region: Region(gap: 24, bandGap: 12, itemGap: 6, chipPadX: 6, chipPadY: 2, badge: 12, passageLines: 3, freeMin: 120),
            color: Colors(print: "#111111", accent: "#111111", voice: "#111111"),
            listMarker: "paren", keepFallback: 48)
    }()

    /// `styles.json` を読む。書いていない項目は既定値になる。知らないキーは警告、型の違いはエラー。
    public static func load(_ data: Data) throws -> (Styles, [Issue]) {
        let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase
        let base = try JSONDecoder().decode(JSONValue.self, from: e.encode(provisional))
        let user = try JSONDecoder().decode(JSONValue.self, from: data)
        guard case .object(let top) = user, top["format"] == .string(formatID) else { throw Issue("format", "形式が \(formatID) ではない") }
        var issues: [Issue] = []
        func merge(_ a: JSONValue, _ b: JSONValue, _ path: String) -> JSONValue {
            guard case .object(var x) = a, case .object(let y) = b else { return b }
            for (k, v) in y.sorted(by: { $0.key < $1.key }) {
                let p = path.isEmpty ? k : "\(path).\(k)"
                if let old = x[k] { x[k] = merge(old, v, p) } else { issues.append(Issue(.warning, "styles.key", "知らない項目「\(p)」は使わない")) }
            }
            return .object(x)
        }
        let merged = merge(base, user, "")
        let d = JSONDecoder(); d.keyDecodingStrategy = .convertFromSnakeCase
        let s = try d.decode(Styles.self, from: JSONEncoder().encode(merged))
        let positive = [s.page.width, s.text.body.size, s.text.body.leading, s.figure.s, s.figure.m, s.figure.l, s.figure.full, s.figure.fallbackAspect]
        guard positive.allSatisfy({ $0 > 0 && $0.isFinite }), s.page.marginLeft + s.page.marginRight < s.page.width else {
            throw Issue("styles.value", "幅・文字の大きさ・図の比率は正の数で、左右の余白は用紙の幅より小さくする")
        }
        return (s, issues)
    }

    public func encoded() throws -> Data {
        let e = JSONEncoder(); e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        return try e.encode(self)
    }

    /// 長さを座標の格子（1/64pt）に載せたもの。レイアウトの入口で必ず通す。比率と行送りはそのまま。
    func onGrid() -> Styles {
        var s = self
        func fix<T>(_ root: WritableKeyPath<Styles, T>, _ paths: [WritableKeyPath<T, Double>]) { for p in paths { s[keyPath: root.appending(path: p)] = snap(s[keyPath: root.appending(path: p)]) } }
        fix(\.page, [\.width, \.marginLeft, \.marginRight])
        fix(\.gap, [\.section, \.block, \.heading, \.lead, \.figure, \.item])
        for f in [\Styles.frame.word, \.frame.title, \.frame.num, \.frame.formula, \.frame.callout, \.frame.problem] { fix(f, [\.line, \.padX, \.padY]) }
        fix(\.indent, [\.symbolGap, \.paren, \.black, \.formula, \.nested])
        fix(\.figure, [\.captionGap, \.gutter])
        fix(\.composite, [\.gutter, \.cellPad, \.minFrame, \.arrowHeight, \.bracketHeight, \.linkLength])
        fix(\.region, [\.gap, \.bandGap, \.itemGap, \.chipPadX, \.chipPadY, \.badge, \.freeMin])
        s.keepFallback = snap(keepFallback)
        return s
    }

    /// 読む幅で開く（§5.1.3）: 本文 17pt、図は全幅。
    public func focused(body: Double = 17) -> Styles {
        var s = self
        let k = body / text.body.size
        func up(_ f: Font) -> Font { var g = f; g.size = snap(f.size * k); return g }
        s.text = Text(body: up(text.body), title: up(text.title), boxed: up(text.boxed), circled: up(text.circled), paren: up(text.paren),
                      black: up(text.black), caption: up(text.caption), label: up(text.label), rubyScale: text.rubyScale, citeScale: text.citeScale)
        s.indent = Indent(symbolGap: snap(indent.symbolGap * k), paren: 0, black: 0, formula: 0, nested: indent.nested)
        s.figure.s = 1; s.figure.m = 1; s.figure.l = 1; s.figure.full = 1; s.figure.maxHeight = .greatestFiniteMagnitude
        s.composite.caseFigure = 1; s.composite.maxFigure = 1
        return s
    }
}
