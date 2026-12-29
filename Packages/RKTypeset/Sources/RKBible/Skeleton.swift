import Foundation
import RKTypeset

/// 骨格（rs-skeleton/1。§7.4）: rs-print/1 のブロック列で、内容を役割名のプレースホルダ（`〈…〉`）に置き換えたもの。
public struct Skeleton: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        public var block: Block
        /// 内容に合わせて数を増減してよい項目（`items`・`frames`・`cols` など）。
        public var repeats: String?
        public init(_ block: Block, repeats: String? = nil) { self.block = block; self.repeats = repeats }
    }
    public static let format = "rs-skeleton/1"
    public var blocks: [Item]
    public init(_ blocks: [Item]) { self.blocks = blocks }

    static let repeatable: [String: Set<String>] = ["cases": ["items"], "steps": ["items"], "list": ["items"], "strip": ["frames"],
                                                    "figtable": ["cols", "rows"], "example": ["solutions"]]

    public func problems() -> [Issue] {
        var out: [Issue] = []
        if blocks.isEmpty { out.append(Issue("skeleton.empty", "骨格が空")) }
        for b in blocks {
            if let r = b.repeats, Self.repeatable[b.block.k]?.contains(r) != true { out.append(Issue("skeleton.repeat", "\(b.block.k) の「\(r)」は繰り返せない")) }
            b.block.walk(sid: "") { if !$0.meta.src.isEmpty || !$0.meta.lineage.isEmpty { out.append(Issue("skeleton.content", "骨格に出典や系譜が残っている")) } }
        }
        return out
    }
}

extension Skeleton: Codable {
    private enum K: String, CodingKey { case format, blocks }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        let f = try c.decode(String.self, forKey: .format)
        guard f == Self.format else { throw Issue("format", "形式が \(Self.format) ではなく \(f)") }
        blocks = try c.decode([Item].self, forKey: .blocks)
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: K.self)
        try c.encode(Self.format, forKey: .format); try c.encode(blocks, forKey: .blocks)
    }
}
extension Skeleton.Item: Codable {
    private enum K: String, CodingKey { case repeats = "repeat" }
    public init(from d: Decoder) throws {
        block = try Block(from: d)
        repeats = try d.container(keyedBy: K.self).decodeIfPresent(String.self, forKey: .repeats)
    }
    public func encode(to e: Encoder) throws {
        try block.encode(to: e)
        var c = e.container(keyedBy: K.self); try c.encodeIfPresent(repeats, forKey: .repeats)
    }
}

// MARK: - シートの部分から骨格を作る（§7.5。LLM を使わないので、オフラインでも指名できる）

public extension Skeleton {
    init(from blocks: [Block]) {
        // 引出線の先だけは、骨格の中で指せるように bid を残す
        var targets = Set<String>(), all = Set<String>()
        func collect(_ b: Block) {
            b.walk(sid: "") { all.insert($0.meta.bid) }
            if case .callout(_, _, let to?) = b.content { targets.insert(to) }
            switch b.content {
            case .strip(_, _, let l), .ref(_, let l): l.forEach(collect)
            case .example(_, _, let s): s.forEach { $0.blocks.forEach(collect) }
            default: break
            }
        }
        blocks.forEach(collect)
        targets.formIntersection(all)
        func bare(_ m: Meta) -> Meta { Meta(targets.contains(m.bid) ? m.bid : "") }
        func hole(_ s: String, _ role: String) -> String { s.isEmpty ? "" : "〈\(role)〉" }
        func hole(_ s: String?, _ role: String) -> String? { s.map { _ in "〈\(role)〉" } }

        func strip(_ b: Block) -> Block {
            let c: Content
            switch b.content {
            case .title: c = .title(text: "〈題〉")
            case .h(let h): c = .h(Head(num: h.num, style: h.style, text: "〈見出し〉"))
            case .p: c = .p(smd: "〈段落〉")
            case .lead(let sym, _): c = .lead(sym: sym, smd: "〈\(Self.leadRoles[sym] ?? "論理行")〉")
            case .formula(_, let boxed, let label): c = .formula(tex: "〈式〉", boxed: boxed, label: label)
            case .fig(let f): c = .fig(Fig(ref: "〈図〉", size: f.size, side: f.side, wrap: f.wrap, caption: hole(f.caption, "図の説明"), labels: []))
            case .figtable(let cols, let rows):
                c = .figtable(cols: cols.map { FigCol(bare($0.meta), head: hole($0.head, "比べるもの"), fig: hole($0.fig, "図")) },
                              rows: rows.map { TableRow(bare($0.meta), head: hole($0.head, "観点"), cells: $0.cells.map { hole($0, "値") }, rel: $0.rel) })
            case .cases(let items):
                c = .cases(items.map { CaseItem(bare($0.meta), label: $0.label, cond: "〈条件〉", smd: hole($0.smd, "説明"), fig: hole($0.fig, "状態を示す図"), result: hole($0.result, "結果")) })
            case .strip(let fs, let arrow, let after):
                c = .strip(frames: fs.map { StripFrame(bare($0.meta), label: $0.label, fig: "〈状態を示す図〉", caption: hole($0.caption, "状態の説明")) },
                           arrow: hole(arrow, "変化の条件"), after: after.map(strip))
            case .pair(let l, let r, let b):
                func side(_ s: PairSide) -> PairSide { PairSide(bare(s.meta), head: hole(s.head, "条件"), fig: "〈図〉", caption: hole(s.caption, "図の説明")) }
                c = .pair(left: side(l), right: side(r), bracket: hole(b, "結論"))
            case .linked(let x, let y, let kind, let label):
                c = .linked(a: FigEnd(bare(x.meta), fig: "〈図〉"), b: FigEnd(bare(y.meta), fig: "〈図〉"), kind: kind, label: hole(label, "つながりの説明"))
            case .callout(let label, _, let to): c = .callout(label: label, smd: "〈着眼点〉", leaderTo: to.flatMap { targets.contains($0) ? $0 : nil })
            case .ref(_, let l): c = .ref(label: "〈参考の題〉", blocks: l.map(strip))
            case .steps(let items): c = .steps(items.map { StepItem(bare($0.meta), label: $0.label, smd: "〈手順〉") })
            case .example(_, _, let sols): c = .example(problem: "〈問題文〉", keyMarks: [], solutions: sols.map { Solution(bare($0.meta), label: "〈解法の名前〉", blocks: $0.blocks.map(strip)) })
            case .list(let items): c = .list(items.map { ListItem(bare($0.meta), smd: "〈項目〉") })
            case .space(let h): c = .space(h: h)
            case .keep: c = .keep(ref: "〈残すカード〉")
            case .figslot(let w, let h, _): c = .figslot(w: w, h: h, hint: "〈描く図〉")
            case .link: c = .link(to: "〈参照先〉", smd: "〈参照の説明〉")
            }
            return Block(bare(b.meta), c)
        }

        // 同じ形の項目の並び（ケース・手順・箇条）は 1 つにまとめ、繰り返しの印を付ける
        self.init(blocks.map { src in
            var b = strip(src)
            switch b.content {
            case .cases(let i) where i.count > 1:
                func fullness(_ c: CaseItem) -> Int { (c.fig == nil ? 0 : 1) + (c.result == nil ? 0 : 1) + (c.meta.bid.isEmpty ? 0 : 4) }
                let best = i.map(fullness).max()!
                b.content = .cases([i.first { fullness($0) == best }!]); return Item(b, repeats: "items")
            case .steps(let i) where i.count > 1: b.content = .steps([i[0]]); return Item(b, repeats: "items")
            case .list(let i) where i.count > 1: b.content = .list([i[0]]); return Item(b, repeats: "items")
            default: return Item(b)
            }
        })
    }

    /// 行頭記号の役割（E6）。
    private static let leadRoles = ["➡": "帰結", "⇨": "推論", "☞": "指示", "…": "補足", "○": "手順", "※": "注"]
}

/// ブロックが使っている要素 E1〜E12（§7.2 の「語彙への写像」を逆にたどる）。E12 は手書きの癖なので含めない。
public func elements(of blocks: [Block]) -> [String] {
    var e = Set<Int>()
    func visit(_ b: Block) {
        switch b.content {
        case .h(let h):
            if h.num != nil { e.insert(7) }
            if h.text.contains("what") || h.text.contains("なぜ") || h.text.contains("？") || h.text.contains("?") { e.insert(1) }
        case .lead: e.insert(6)
        case .formula(_, let boxed, _): if boxed { e.insert(8) }
        case .fig: e.insert(4)
        case .figtable: e.insert(5)
        case .cases(let i): e.insert(7); if i.contains(where: { $0.fig != nil }) { e.insert(4) }
        case .strip(_, _, let l): e.insert(9); l.forEach(visit)
        case .pair, .linked: e.insert(9)
        case .callout: e.insert(8)
        case .ref(_, let l): l.forEach(visit)
        case .steps: e.insert(7)
        case .example(_, let marks, let s): e.insert(7); if !marks.isEmpty { e.insert(8) }; s.forEach { $0.blocks.forEach(visit) }
        case .space: e.insert(11)
        default: break
        }
    }
    for b in blocks {
        visit(b)
        b.walk(sid: "") { n in
            for s in [n.main] + n.others {
                let t = SMDText(s)
                if t.hasVoice { e.insert(2) }
                if t.runs.contains(where: { $0.box != nil }) { e.insert(3) }
                if t.runs.contains(where: { $0.bold || $0.underline }) { e.insert(10) }
            }
        }
    }
    return e.sorted().map { "E\($0)" }
}
