import RKTypeset

extension Block {
    /// 形を変えずに、目印（bid など）と参照だけを書き換える。複合ブロックの要素と、中のブロックにも掛ける。
    func rewritten(meta f: (Meta) -> Meta, ref g: (String) -> String) -> Block {
        func go(_ b: Block) -> Block { b.rewritten(meta: f, ref: g) }
        let m = f(meta)
        let c: Content
        switch content {
        case .fig(var x): x.ref = g(x.ref); c = .fig(x)
        case .figtable(let cols, let rows):
            c = .figtable(cols: cols.map { FigCol(f($0.meta), head: $0.head, fig: $0.fig.map(g)) }, rows: rows.map { var r = $0; r.meta = f($0.meta); return r })
        case .cases(let items): c = .cases(items.map { var i = $0; i.meta = f($0.meta); i.fig = $0.fig.map(g); return i })
        case .strip(let frames, let arrow, let after):
            c = .strip(frames: frames.map { StripFrame(f($0.meta), label: $0.label, fig: g($0.fig), caption: $0.caption) }, arrow: arrow, after: after.map(go))
        case .pair(let l, let r, let bracket):
            func side(_ s: PairSide) -> PairSide { PairSide(f(s.meta), head: s.head, fig: g(s.fig), caption: s.caption) }
            c = .pair(left: side(l), right: side(r), bracket: bracket)
        case .linked(let a, let b, let kind, let label): c = .linked(a: FigEnd(f(a.meta), fig: g(a.fig)), b: FigEnd(f(b.meta), fig: g(b.fig)), kind: kind, label: label)
        case .ref(let label, let blocks): c = .ref(label: label, blocks: blocks.map(go))
        case .steps(let items): c = .steps(items.map { StepItem(f($0.meta), label: $0.label, smd: $0.smd) })
        case .list(let items): c = .list(items.map { ListItem(f($0.meta), smd: $0.smd) })
        case .example(let problem, let marks, let sols):
            c = .example(problem: problem, keyMarks: marks, solutions: sols.map { Solution(f($0.meta), label: $0.label, blocks: $0.blocks.map(go)) })
        case .keep(let r): c = .keep(ref: g(r))
        case .link(let to, let smd): c = .link(to: g(to), smd: smd)
        case .title, .h, .p, .lead, .formula, .callout, .space, .figslot: c = content
        }
        return Block(m, c)
    }
}

/// 骨格を LLM に見せる形（§6.7「nominate の `skeleton` も、同じブロックの形を使う」）。
struct SkeletonWire: Codable, Equatable, Sendable {
    /// 内容に合わせて数を増減してよいブロックと、その slot
    struct Repeat: Codable, Equatable, Sendable { var bid: String, slot: String }
    var blocks: [WireBlock]
    var repeats: [Repeat]
}

extension Skeleton {
    /// 番号の無い所に bid を振って平坦にする。同じ骨格からは、いつも同じ番号になる。
    var wire: SkeletonWire {
        var used = Set<String>(), next = 0
        for i in blocks { i.block.walk(sid: "") { used.insert($0.meta.bid) } }
        func number(_ m: Meta) -> Meta {
            guard m.bid.isEmpty else { return m }
            var out = m
            repeat { next += 1; out.bid = "b\(next)" } while used.contains(out.bid)
            return out
        }
        let numbered = blocks.map { Item($0.block.rewritten(meta: number, ref: { $0 }), repeats: $0.repeats) }
        let doc = PrintDoc(eid: "", rid: "", chapterID: nil, sections: [Section(sid: "s1", blocks: numbered.map(\.block))])
        return SkeletonWire(blocks: flatten(doc).blocks, repeats: numbered.compactMap { i in i.repeats.map { .init(bid: i.block.bid, slot: $0) } })
    }

    /// 平坦な形から戻す。図などの参照は `〈…〉` のままでよい。形が違えば `UnflattenError` か `BibleError.invalid` を投げる。
    init(_ w: SkeletonWire) throws {
        let hole = "obj:〈"
        var blocks = w.blocks
        for i in blocks.indices {
            blocks[i].sid = "s1"
            for j in blocks[i].attrs.indices where ["fig", "ref", "to"].contains(blocks[i].attrs[j].key) && blocks[i].attrs[j].value.hasPrefix("〈") {
                blocks[i].attrs[j].value = "obj:" + blocks[i].attrs[j].value
            }
        }
        let doc = try unflatten(WireDoc(sections: [WireSection(sid: "s1")], blocks: blocks), eid: "", rid: "", chapterID: nil, patternRevs: [:])
        // 引出線の先だけは、骨格の中で指せるように番号を残す
        let targets = Set(blocks.flatMap { $0.attrs.filter { $0.key == "leader_to" }.map(\.value) })
        let repeats = Dictionary(w.repeats.map { ($0.bid, $0.slot) }, uniquingKeysWith: { a, _ in a })
        self.init(doc.sections[0].blocks.map { b in
            Item(
                b.rewritten(meta: { var m = $0; if !targets.contains(m.bid) { m.bid = "" }; return m }, ref: { $0.hasPrefix(hole) ? String($0.dropFirst(4)) : $0 }),
                repeats: repeats[b.bid])
        })
        let problems = self.problems()
        if problems.hasErrors { throw BibleError.invalid(problems) }
    }
}
