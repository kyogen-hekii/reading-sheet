import Foundation

// rs-print/1 — リージョンの印刷層（DESIGN.md §4.9）。20 種類のブロックを入れ子のまま持つ。

public struct PrintDoc: Equatable, Sendable {
    public static let format = "rs-print/1"
    public var eid: String, rid: String, chapterID: String?
    public var sections: [Section]
    public var unused: [String]
    public init(eid: String, rid: String, chapterID: String?, sections: [Section], unused: [String] = []) {
        self.eid = eid; self.rid = rid; self.chapterID = chapterID; self.sections = sections; self.unused = unused
    }
}

public struct Section: Equatable, Sendable {
    public var sid: String
    public var pattern: PatternRef?
    public var head: Head?
    public var blocks: [Block]
    public init(sid: String, pattern: PatternRef? = nil, head: Head? = nil, blocks: [Block]) {
        self.sid = sid; self.pattern = pattern; self.head = head; self.blocks = blocks
    }
}

public struct PatternRef: Codable, Equatable, Hashable, Sendable {
    public var id: String, rev: Int
    public init(id: String, rev: Int) { self.id = id; self.rev = rev }
}

/// 番号の 4 段（E7: 枠数字 → 丸数字 → 括弧数字 → 黒丸数字）。
public enum NumStyle: String, Codable, CaseIterable, Sendable { case boxed, circled, paren, black }

public struct Head: Equatable, Sendable {
    public var num: String?, style: NumStyle?, text: String
    public init(num: String? = nil, style: NumStyle? = nil, text: String) { self.num = num; self.style = style; self.text = text }
}

/// どのブロック・要素にも共通の項目。
public struct Meta: Equatable, Sendable {
    public var bid: String, src: [String], lineage: [String], quote: Bool
    public init(_ bid: String, src: [String] = [], lineage: [String] = [], quote: Bool = false) {
        self.bid = bid; self.src = src; self.lineage = lineage; self.quote = quote
    }
}

public enum FigSize: String, Codable, CaseIterable, Sendable { case S, M, L, full }
public enum FigSide: String, Codable, CaseIterable, Sendable { case left, right, center }
public enum LinkKind: String, Codable, CaseIterable, Sendable { case dashed, arrow }

public struct Block: Equatable, Sendable {
    public var meta: Meta
    public var content: Content
    public init(_ meta: Meta, _ content: Content) { self.meta = meta; self.content = content }
    public var bid: String { meta.bid }
    public var k: String { content.k }
}

public indirect enum Content: Equatable, Sendable {
    case title(text: String)
    case h(Head)
    case p(smd: String)
    case lead(sym: String, smd: String)
    case formula(tex: String, boxed: Bool, label: String?)
    case fig(Fig)
    case figtable(cols: [FigCol], rows: [TableRow])
    case cases([CaseItem])
    case strip(frames: [StripFrame], arrow: String?, after: [Block])
    case pair(left: PairSide, right: PairSide, bracket: String)
    case linked(a: FigEnd, b: FigEnd, kind: LinkKind, label: String)
    case callout(label: String?, smd: String, leaderTo: String?)
    case ref(label: String, blocks: [Block])
    case steps([StepItem])
    case example(problem: String, keyMarks: [String], solutions: [Solution])
    case list([ListItem])
    case space(h: Double)
    case keep(ref: String)
    case figslot(w: Double, h: Double, hint: String)
    case link(to: String, smd: String)

    public static let kinds = ["title", "h", "p", "lead", "formula", "fig", "figtable", "cases", "strip", "pair",
                               "linked", "callout", "ref", "steps", "example", "list", "space", "keep", "figslot", "link"]
    public static let leadSymbols = ["➡", "⇨", "☞", "…", "○", "※"]

    public var k: String {
        switch self {
        case .title: "title"
        case .h: "h"
        case .p: "p"
        case .lead: "lead"
        case .formula: "formula"
        case .fig: "fig"
        case .figtable: "figtable"
        case .cases: "cases"
        case .strip: "strip"
        case .pair: "pair"
        case .linked: "linked"
        case .callout: "callout"
        case .ref: "ref"
        case .steps: "steps"
        case .example: "example"
        case .list: "list"
        case .space: "space"
        case .keep: "keep"
        case .figslot: "figslot"
        case .link: "link"
        }
    }
}

/// 印刷層の図の参照。`kocr://…/fig/…` そのものは本の出典、
/// そこへ `#sha256=<hex>` を付けたものは、その画像実体に固定された参照。
public enum FigureRef {
    public static let sha256Marker = "#sha256="
    public static func pin(_ source: String, sha256: String) -> String { source + sha256Marker + sha256 }
    public static func unpin(_ ref: String) -> String {
        guard let at = ref.range(of: sha256Marker) else { return ref }
        return String(ref[..<at.lowerBound])
    }
    public static func sha256(_ ref: String) -> String? {
        guard let at = ref.range(of: sha256Marker) else { return nil }
        return String(ref[at.upperBound...])
    }
}

public struct Fig: Equatable, Sendable {
    public var ref: String, size: FigSize, side: FigSide, wrap: Bool, caption: String, labels: [String]
    public init(ref: String, size: FigSize, side: FigSide = .center, wrap: Bool = false, caption: String = "", labels: [String] = []) {
        self.ref = ref; self.size = size; self.side = side; self.wrap = wrap; self.caption = caption; self.labels = labels
    }
}
public struct FigCol: Equatable, Sendable {
    public var meta: Meta, head: String, fig: String?
    public init(_ meta: Meta, head: String, fig: String? = nil) { self.meta = meta; self.head = head; self.fig = fig }
}
public struct TableRow: Equatable, Sendable {
    public var meta: Meta, head: String, cells: [String], rel: [String]
    public init(_ meta: Meta, head: String, cells: [String], rel: [String] = []) {
        self.meta = meta; self.head = head; self.cells = cells; self.rel = rel
    }
}
public struct CaseItem: Equatable, Sendable {
    public var meta: Meta, label: String, cond: String, smd: String, fig: String?, result: String?
    public init(_ meta: Meta, label: String, cond: String, smd: String, fig: String? = nil, result: String? = nil) {
        self.meta = meta; self.label = label; self.cond = cond; self.smd = smd; self.fig = fig; self.result = result
    }
}
public struct StripFrame: Equatable, Sendable {
    public var meta: Meta, label: String?, fig: String, caption: String
    public init(_ meta: Meta, label: String? = nil, fig: String, caption: String) {
        self.meta = meta; self.label = label; self.fig = fig; self.caption = caption
    }
}
public struct PairSide: Equatable, Sendable {
    public var meta: Meta, head: String?, fig: String, caption: String
    public init(_ meta: Meta, head: String? = nil, fig: String, caption: String = "") {
        self.meta = meta; self.head = head; self.fig = fig; self.caption = caption
    }
}
public struct FigEnd: Equatable, Sendable {
    public var meta: Meta, fig: String
    public init(_ meta: Meta, fig: String) { self.meta = meta; self.fig = fig }
}
public struct StepItem: Equatable, Sendable {
    public var meta: Meta, label: String, smd: String
    public init(_ meta: Meta, label: String, smd: String) { self.meta = meta; self.label = label; self.smd = smd }
}
public struct ListItem: Equatable, Sendable {
    public var meta: Meta, smd: String
    public init(_ meta: Meta, smd: String) { self.meta = meta; self.smd = smd }
}
public struct Solution: Equatable, Sendable {
    public var meta: Meta, label: String, blocks: [Block]
    public init(_ meta: Meta, label: String, blocks: [Block]) { self.meta = meta; self.label = label; self.blocks = blocks }
}

// MARK: - 走査

/// ブロックと、複合ブロックの要素を同じ形で見せたもの（検証・系譜・骨格づくりに使う）。
public struct Node: Sendable {
    public var meta: Meta
    /// ブロックの種類。要素は `cases.items` のように「親の種類.スロット」。
    public var kind: String
    public var parent: String?
    public var sid: String
    /// 主な文（wire の `smd`）。原文の一致はここだけを比べる（§6.8）。
    public var main: String
    /// 主な文以外の文（条件・結果・セルなど）。
    public var others: [String]
    /// 図の参照（`obj:`・`kocr://`）。
    public var figs: [String]
}

public extension Block {
    func walk(sid: String, parent: String? = nil, _ visit: (Node) -> Void) {
        func node(_ m: Meta, _ kind: String, _ parent: String?, _ main: String = "", _ others: [String] = [], _ figs: [String?] = []) {
            visit(Node(meta: m, kind: kind, parent: parent, sid: sid, main: main, others: others, figs: figs.compactMap { $0 }))
        }
        switch content {
        case .title(let t): node(meta, k, parent, t)
        case .h(let h): node(meta, k, parent, h.text)
        case .p(let s), .lead(_, let s), .callout(_, let s, _), .link(_, let s): node(meta, k, parent, s)
        case .formula, .space, .keep: node(meta, k, parent)
        case .figslot(_, _, let hint): node(meta, k, parent, hint)
        case .fig(let f): node(meta, k, parent, f.caption, f.labels, [f.ref])
        case .figtable(let cols, let rows):
            node(meta, k, parent)
            for c in cols { node(c.meta, "figtable.cols", bid, c.head, [], [c.fig]) }
            for r in rows { node(r.meta, "figtable.rows", bid, r.head, r.cells) }
        case .cases(let items):
            node(meta, k, parent)
            for i in items { node(i.meta, "cases.items", bid, i.smd, [i.cond] + (i.result.map { [$0] } ?? []), [i.fig]) }
        case .strip(let frames, let arrow, let after):
            node(meta, k, parent, "", arrow.map { [$0] } ?? [])
            for f in frames { node(f.meta, "strip.frames", bid, f.caption, [], [f.fig]) }
            for b in after { b.walk(sid: sid, parent: bid, visit) }
        case .pair(let l, let r, let bracket):
            node(meta, k, parent, bracket)
            node(l.meta, "pair.left", bid, l.caption, l.head.map { [$0] } ?? [], [l.fig])
            node(r.meta, "pair.right", bid, r.caption, r.head.map { [$0] } ?? [], [r.fig])
        case .linked(let a, let b, _, let label):
            node(meta, k, parent, label)
            node(a.meta, "linked.a", bid, "", [], [a.fig]); node(b.meta, "linked.b", bid, "", [], [b.fig])
        case .ref(let label, let blocks):
            node(meta, k, parent, "", [label])
            for b in blocks { b.walk(sid: sid, parent: bid, visit) }
        case .steps(let items):
            node(meta, k, parent)
            for i in items { node(i.meta, "steps.items", bid, i.smd) }
        case .list(let items):
            node(meta, k, parent)
            for i in items { node(i.meta, "list.items", bid, i.smd) }
        case .example(let problem, _, let solutions):
            node(meta, k, parent, problem)
            for s in solutions {
                node(s.meta, "example.solutions", bid, "", [s.label])
                for b in s.blocks { b.walk(sid: sid, parent: s.meta.bid, visit) }
            }
        }
    }
}

public extension PrintDoc {
    /// 読む順（親が子より先）。
    var nodes: [Node] {
        var out: [Node] = []
        for s in sections { for b in s.blocks { b.walk(sid: s.sid) { out.append($0) } } }
        return out
    }
}

// MARK: - JSON

extension PrintDoc: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        let f = try r.str("format")
        guard f == Self.format else { throw Issue("format", "形式が \(Self.format) ではなく \(f)") }
        self.init(eid: try r.str("eid"), rid: try r.str("rid"), chapterID: try r.opt("chapter_id"),
                  sections: try r.req("sections"), unused: try r.list("unused"))
    }
    public func encode(to e: Encoder) throws {
        var w = Writer(e)
        try w.req("format", Self.format); try w.req("eid", eid); try w.req("rid", rid); try w.opt("chapter_id", chapterID)
        try w.req("sections", sections); try w.req("unused", unused)
    }
}
extension Section: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        self.init(sid: try r.str("sid"), pattern: try r.opt("pattern"), head: try r.opt("head"), blocks: try r.req("blocks"))
    }
    public func encode(to e: Encoder) throws {
        var w = Writer(e)
        try w.req("sid", sid); try w.opt("pattern", pattern); try w.opt("head", head); try w.req("blocks", blocks)
    }
}
extension Head: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        self.init(num: try r.opt("num"), style: try r.opt("num_style"), text: try r.strOrEmpty("text"))
    }
    public func encode(to e: Encoder) throws {
        var w = Writer(e); try w.opt("num", num); try w.opt("num_style", style); try w.req("text", text)
    }
}
extension Meta: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        // 骨格（rs-skeleton/1）のブロックは bid を持たない。print.json での欠落は validate が見つける。
        self.init(try r.strOrEmpty("bid"), src: try r.list("src"), lineage: try r.list("lineage"), quote: try r.flag("quote"))
    }
    public func encode(to e: Encoder) throws {
        var w = Writer(e); try w.text("bid", bid); try w.list("src", src); try w.list("lineage", lineage); try w.flag("quote", quote)
    }
}

extension FigCol: Codable {
    public init(from d: Decoder) throws { let r = try Reader(d); self.init(try Meta(from: d), head: try r.strOrEmpty("head"), fig: try r.opt("fig")) }
    public func encode(to e: Encoder) throws { try meta.encode(to: e); var w = Writer(e); try w.req("head", head); try w.opt("fig", fig) }
}
extension TableRow: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        self.init(try Meta(from: d), head: try r.strOrEmpty("head"), cells: try r.list("cells"), rel: try r.list("rel"))
    }
    public func encode(to e: Encoder) throws {
        try meta.encode(to: e); var w = Writer(e); try w.req("head", head); try w.req("cells", cells); try w.list("rel", rel)
    }
}
extension CaseItem: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        self.init(try Meta(from: d), label: try r.str("label"), cond: try r.str("cond_smd"), smd: try r.strOrEmpty("smd"),
                  fig: try r.opt("fig"), result: try r.opt("result_smd"))
    }
    public func encode(to e: Encoder) throws {
        try meta.encode(to: e); var w = Writer(e)
        try w.req("label", label); try w.req("cond_smd", cond); try w.req("smd", smd); try w.opt("fig", fig); try w.opt("result_smd", result)
    }
}
extension StripFrame: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        self.init(try Meta(from: d), label: try r.opt("label"), fig: try r.str("fig"), caption: try r.strOrEmpty("caption_smd"))
    }
    public func encode(to e: Encoder) throws {
        try meta.encode(to: e); var w = Writer(e); try w.opt("label", label); try w.req("fig", fig); try w.text("caption_smd", caption)
    }
}
extension PairSide: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        self.init(try Meta(from: d), head: try r.opt("head"), fig: try r.str("fig"), caption: try r.strOrEmpty("caption"))
    }
    public func encode(to e: Encoder) throws {
        try meta.encode(to: e); var w = Writer(e); try w.opt("head", head); try w.req("fig", fig); try w.text("caption", caption)
    }
}
extension FigEnd: Codable {
    public init(from d: Decoder) throws { self.init(try Meta(from: d), fig: try Reader(d).str("fig")) }
    public func encode(to e: Encoder) throws { try meta.encode(to: e); var w = Writer(e); try w.req("fig", fig) }
}
extension StepItem: Codable {
    public init(from d: Decoder) throws { let r = try Reader(d); self.init(try Meta(from: d), label: try r.str("label"), smd: try r.strOrEmpty("smd")) }
    public func encode(to e: Encoder) throws { try meta.encode(to: e); var w = Writer(e); try w.req("label", label); try w.req("smd", smd) }
}
extension ListItem: Codable {
    public init(from d: Decoder) throws { self.init(try Meta(from: d), smd: try Reader(d).strOrEmpty("smd")) }
    public func encode(to e: Encoder) throws { try meta.encode(to: e); var w = Writer(e); try w.req("smd", smd) }
}
extension Solution: Codable {
    public init(from d: Decoder) throws { let r = try Reader(d); self.init(try Meta(from: d), label: try r.str("label"), blocks: try r.list("blocks")) }
    public func encode(to e: Encoder) throws { try meta.encode(to: e); var w = Writer(e); try w.req("label", label); try w.req("blocks", blocks) }
}

private struct ArrowBox: Codable { var text: String }
private struct LinkBox: Codable { var kind: LinkKind; var label_smd: String? }

extension Block: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        meta = try Meta(from: d)
        let k = try r.str("k")
        switch k {
        case "title": content = .title(text: try r.strOrEmpty("text"))
        case "h": content = .h(try Head(from: d))
        case "p": content = .p(smd: try r.strOrEmpty("smd"))
        case "lead": content = .lead(sym: try r.str("sym"), smd: try r.strOrEmpty("smd"))
        case "formula": content = .formula(tex: try r.str("tex"), boxed: try r.flag("boxed"), label: try r.opt("label"))
        case "fig":
            content = .fig(Fig(ref: try r.str("ref"), size: try r.req("size"), side: try r.opt("side") ?? .center,
                               wrap: try r.flag("wrap"), caption: try r.strOrEmpty("caption"), labels: try r.list("labels")))
        case "figtable": content = .figtable(cols: try r.list("cols"), rows: try r.list("rows"))
        case "cases": content = .cases(try r.list("items"))
        case "strip":
            content = .strip(frames: try r.list("frames"), arrow: try r.opt("arrow", ArrowBox.self)?.text, after: try r.list("after"))
        case "pair": content = .pair(left: try r.req("left"), right: try r.req("right"), bracket: try r.strOrEmpty("bracket_smd"))
        case "linked":
            let l: LinkBox = try r.req("link")
            content = .linked(a: try r.req("a"), b: try r.req("b"), kind: l.kind, label: l.label_smd ?? "")
        case "callout": content = .callout(label: try r.opt("label"), smd: try r.strOrEmpty("smd"), leaderTo: try r.opt("leader_to"))
        case "ref": content = .ref(label: try r.str("label"), blocks: try r.list("blocks"))
        case "steps": content = .steps(try r.list("items"))
        case "example":
            content = .example(problem: try r.strOrEmpty("problem_smd"), keyMarks: try r.list("key_marks"), solutions: try r.list("solutions"))
        case "list": content = .list(try r.list("items"))
        case "space": content = .space(h: try r.req("h"))
        case "keep": content = .keep(ref: try r.str("ref"))
        case "figslot": content = .figslot(w: try r.req("w"), h: try r.req("h"), hint: try r.strOrEmpty("hint"))
        case "link": content = .link(to: try r.str("to"), smd: try r.strOrEmpty("smd"))
        default: throw Issue("k", bid: meta.bid, "知らないブロックの種類「\(k)」")
        }
    }

    public func encode(to e: Encoder) throws {
        try meta.encode(to: e)
        var w = Writer(e)
        try w.req("k", k)
        switch content {
        case .title(let t): try w.req("text", t)
        case .h(let h): try h.encode(to: e)
        case .p(let s): try w.req("smd", s)
        case .lead(let sym, let s): try w.req("sym", sym); try w.req("smd", s)
        case .formula(let tex, let boxed, let label): try w.req("tex", tex); try w.flag("boxed", boxed); try w.opt("label", label)
        case .fig(let f):
            try w.req("ref", f.ref); try w.req("size", f.size); try w.req("side", f.side); try w.flag("wrap", f.wrap)
            try w.text("caption", f.caption); try w.list("labels", f.labels)
        case .figtable(let cols, let rows): try w.req("cols", cols); try w.req("rows", rows)
        case .cases(let items): try w.req("items", items)
        case .strip(let frames, let arrow, let after):
            try w.req("frames", frames); try w.opt("arrow", arrow.map(ArrowBox.init(text:))); try w.list("after", after)
        case .pair(let l, let r, let b): try w.req("left", l); try w.req("right", r); try w.text("bracket_smd", b)
        case .linked(let a, let b, let kind, let label):
            try w.req("a", a); try w.req("b", b); try w.req("link", LinkBox(kind: kind, label_smd: label.isEmpty ? nil : label))
        case .callout(let label, let s, let to): try w.opt("label", label); try w.req("smd", s); try w.opt("leader_to", to)
        case .ref(let label, let blocks): try w.req("label", label); try w.req("blocks", blocks)
        case .steps(let items): try w.req("items", items)
        case .example(let p, let marks, let sols): try w.req("problem_smd", p); try w.list("key_marks", marks); try w.req("solutions", sols)
        case .list(let items): try w.req("items", items)
        case .space(let h): try w.req("h", h)
        case .keep(let ref): try w.req("ref", ref)
        case .figslot(let fw, let fh, let hint): try w.req("w", fw); try w.req("h", fh); try w.text("hint", hint)
        case .link(let to, let s): try w.req("to", to); try w.req("smd", s)
        }
    }
}
