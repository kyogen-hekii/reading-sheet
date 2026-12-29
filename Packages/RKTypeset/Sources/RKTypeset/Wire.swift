import Foundation

// rs-print-wire/1 — LLM が返す平坦な形（DESIGN.md §6.7）。

public struct WireDoc: Equatable, Sendable {
    public static let format = "rs-print-wire/1"
    public var sections: [WireSection], blocks: [WireBlock], unused: [String]
    public init(sections: [WireSection], blocks: [WireBlock], unused: [String] = []) {
        self.sections = sections; self.blocks = blocks; self.unused = unused
    }
}
public struct WireSection: Equatable, Sendable {
    public var sid: String, patternRef: String?, headNum: String?, headNumStyle: String?, headText: String?
    public init(sid: String, patternRef: String? = nil, headNum: String? = nil, headNumStyle: String? = nil, headText: String? = nil) {
        self.sid = sid; self.patternRef = patternRef; self.headNum = headNum; self.headNumStyle = headNumStyle; self.headText = headText
    }
}
public struct WireAttr: Codable, Equatable, Sendable {
    public var key: String, value: String
    public init(_ key: String, _ value: String) { self.key = key; self.value = value }
}
public struct WireBlock: Equatable, Sendable {
    public var bid: String, sid: String, parent: String?, slot: String?, k: String
    public var smd: String, attrs: [WireAttr], src: [String], lineage: [String]
    public init(bid: String, sid: String, parent: String? = nil, slot: String? = nil, k: String, smd: String = "",
                attrs: [WireAttr] = [], src: [String] = [], lineage: [String] = []) {
        self.bid = bid; self.sid = sid; self.parent = parent; self.slot = slot; self.k = k
        self.smd = smd; self.attrs = attrs; self.src = src; self.lineage = lineage
    }
}

// 構造化出力では全部の項目が必須なので、無い値も null で書く。
extension WireDoc: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        let f = try r.str("format")
        guard f == Self.format else { throw Issue("format", "形式が \(Self.format) ではなく \(f)") }
        self.init(sections: try r.req("sections"), blocks: try r.req("blocks"), unused: try r.list("unused"))
    }
    public func encode(to e: Encoder) throws {
        var w = Writer(e)
        try w.req("format", Self.format); try w.req("sections", sections); try w.req("blocks", blocks); try w.req("unused", unused)
    }
}
extension WireSection: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        self.init(sid: try r.str("sid"), patternRef: try r.opt("pattern_ref"), headNum: try r.opt("head_num"),
                  headNumStyle: try r.opt("head_num_style"), headText: try r.opt("head_text"))
    }
    public func encode(to e: Encoder) throws {
        var w = Writer(e)
        try w.req("sid", sid); try w.req("pattern_ref", patternRef); try w.req("head_num", headNum)
        try w.req("head_num_style", headNumStyle); try w.req("head_text", headText)
    }
}
extension WireBlock: Codable {
    public init(from d: Decoder) throws {
        let r = try Reader(d)
        self.init(bid: try r.str("bid"), sid: try r.str("sid"), parent: try r.opt("parent"), slot: try r.opt("slot"), k: try r.str("k"),
                  smd: try r.strOrEmpty("smd"), attrs: try r.list("attrs"), src: try r.list("src"), lineage: try r.list("lineage"))
    }
    public func encode(to e: Encoder) throws {
        var w = Writer(e)
        try w.req("bid", bid); try w.req("sid", sid); try w.req("parent", parent); try w.req("slot", slot); try w.req("k", k)
        try w.req("smd", smd); try w.req("attrs", attrs); try w.req("src", src); try w.req("lineage", lineage)
    }
}

// MARK: - 対応表（§6.7 の表をそのままデータにしたもの）

public struct AttrSpec: Sendable {
    public enum Kind: Sendable { case text, smd, tex, bool, number, choice([String]), figRef, objRef, bidRef, linkRef }
    public var key: String, kind: Kind, required: Bool, repeats: Bool
    /// 空の値を許すか（規則 6: `cell` と `rel` だけ）。
    public var allowsEmpty: Bool
    init(_ key: String, _ kind: Kind, required: Bool = false, repeats: Bool = false, allowsEmpty: Bool = false) {
        self.key = key; self.kind = kind; self.required = required; self.repeats = repeats; self.allowsEmpty = allowsEmpty
    }
}
public struct SlotSpec: Sendable {
    public enum Shape: Sendable { case indexed, single, group }
    public var name: String, shape: Shape, required: Bool
    init(_ name: String, _ shape: Shape, required: Bool = true) { self.name = name; self.shape = shape; self.required = required }
}
public struct KindSpec: Sendable {
    /// `smd` に文を書けるか（表の「（空）」なら false）。
    public var usesSMD: Bool
    public var attrs: [AttrSpec], slots: [SlotSpec], quote: Bool
    init(smd: Bool, _ attrs: [AttrSpec] = [], slots: [SlotSpec] = [], quote: Bool = false) {
        usesSMD = smd; self.attrs = attrs; self.slots = slots; self.quote = quote
    }
}

public enum WireSpec {
    static let numStyles = NumStyle.allCases.map(\.rawValue)

    /// キーはブロックの種類、または `cases.items` のような要素の種類。
    public static let table: [String: KindSpec] = [
        "title": KindSpec(smd: true),
        "h": KindSpec(smd: true, [AttrSpec("num", .text), AttrSpec("num_style", .choice(numStyles))]),
        "p": KindSpec(smd: true, quote: true),
        "lead": KindSpec(smd: true, [AttrSpec("sym", .choice(Content.leadSymbols), required: true)], quote: true),
        "formula": KindSpec(smd: false, [AttrSpec("tex", .tex, required: true), AttrSpec("boxed", .bool), AttrSpec("label", .text)]),
        "fig": KindSpec(smd: true, [AttrSpec("ref", .figRef, required: true),
                                    AttrSpec("size", .choice(FigSize.allCases.map(\.rawValue)), required: true),
                                    AttrSpec("side", .choice(FigSide.allCases.map(\.rawValue))),
                                    AttrSpec("wrap", .bool), AttrSpec("label", .text, repeats: true)]),
        "figtable": KindSpec(smd: false, slots: [SlotSpec("cols", .indexed), SlotSpec("rows", .indexed)]),
        "figtable.cols": KindSpec(smd: true, [AttrSpec("fig", .figRef)]),
        "figtable.rows": KindSpec(smd: true, [AttrSpec("cell", .smd, required: true, repeats: true, allowsEmpty: true),
                                              AttrSpec("rel", .text, repeats: true, allowsEmpty: true)], quote: true),
        "cases": KindSpec(smd: false, slots: [SlotSpec("items", .indexed)]),
        "cases.items": KindSpec(smd: true, [AttrSpec("label", .text, required: true), AttrSpec("cond", .smd, required: true),
                                            AttrSpec("fig", .figRef), AttrSpec("result", .smd)], quote: true),
        "strip": KindSpec(smd: false, [AttrSpec("arrow", .text)], slots: [SlotSpec("frames", .indexed), SlotSpec("after", .group, required: false)]),
        "strip.frames": KindSpec(smd: true, [AttrSpec("label", .text), AttrSpec("fig", .figRef, required: true)]),
        "pair": KindSpec(smd: true, slots: [SlotSpec("left", .single), SlotSpec("right", .single)]),
        "pair.left": KindSpec(smd: true, [AttrSpec("head", .text), AttrSpec("fig", .figRef, required: true)]),
        "pair.right": KindSpec(smd: true, [AttrSpec("head", .text), AttrSpec("fig", .figRef, required: true)]),
        "linked": KindSpec(smd: true, [AttrSpec("link_kind", .choice(LinkKind.allCases.map(\.rawValue)), required: true)],
                           slots: [SlotSpec("a", .single), SlotSpec("b", .single)]),
        "linked.a": KindSpec(smd: false, [AttrSpec("fig", .figRef, required: true)]),
        "linked.b": KindSpec(smd: false, [AttrSpec("fig", .figRef, required: true)]),
        "callout": KindSpec(smd: true, [AttrSpec("label", .text), AttrSpec("leader_to", .bidRef)], quote: true),
        "ref": KindSpec(smd: false, [AttrSpec("label", .text, required: true)], slots: [SlotSpec("blocks", .group, required: false)]),
        "steps": KindSpec(smd: false, slots: [SlotSpec("items", .indexed)]),
        "steps.items": KindSpec(smd: true, [AttrSpec("label", .text, required: true)], quote: true),
        "example": KindSpec(smd: true, [AttrSpec("key_mark", .text, repeats: true)], slots: [SlotSpec("solutions", .indexed, required: false)], quote: true),
        "example.solutions": KindSpec(smd: false, [AttrSpec("label", .text, required: true)], slots: [SlotSpec("blocks", .group, required: false)]),
        "list": KindSpec(smd: false, slots: [SlotSpec("items", .indexed)]),
        "list.items": KindSpec(smd: true, quote: true),
        "space": KindSpec(smd: false, [AttrSpec("h", .number, required: true)]),
        "keep": KindSpec(smd: false, [AttrSpec("ref", .objRef, required: true)]),
        "figslot": KindSpec(smd: true, [AttrSpec("w", .number, required: true), AttrSpec("h", .number, required: true)]),
        "link": KindSpec(smd: true, [AttrSpec("to", .linkRef, required: true)]),
    ]
    /// 親をたどれる回数の上限（規則 8）。
    public static let maxAncestors = 4

    static func isBid(_ s: String) -> Bool {
        let u = Array(s.utf8)
        return u.count >= 2 && u[0] == UInt8(ascii: "b") && u.dropFirst().allSatisfy { $0 >= 48 && $0 <= 57 }
    }
    /// 10 進の数字（正の数）。
    static func number(_ s: String) -> Double? {
        let parts = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { $0 >= 48 && $0 <= 57 } }),
              let v = Double(s), v > 0, v.isFinite else { return nil }
        return v
    }
    static func format(_ v: Double) -> String { v == v.rounded() && abs(v) < 1e15 ? String(Int(v)) : "\(v)" }

    static func problem(_ v: String, _ kind: AttrSpec.Kind) -> String? {
        func hasBody(_ p: String) -> Bool { v.hasPrefix(p) && v.utf8.count > p.utf8.count }
        switch kind {
        case .text, .smd: return nil
        case .tex: return v.contains("$") ? "TeX に $ は付けない" : nil
        case .bool: return v == "true" || v == "false" ? nil : "true か false で書く"
        case .number: return number(v) == nil ? "正の 10 進の数字（pt）で書く" : nil
        case .choice(let c): return c.contains(v) ? nil : "\(c.joined(separator: " / ")) のどれか"
        case .figRef: return hasBody("obj:") || hasBody("kocr://") ? nil : "obj:… か kocr://… で書く"
        case .objRef: return hasBody("obj:") ? nil : "obj:… で書く"
        case .bidRef: return isBid(v) ? nil : "bid（b と数字）で書く"
        case .linkRef: return hasBody("obj:") || hasBody("kocr://") || hasBody("rs://") || isBid(v) ? nil : "kocr://…・rs://…・obj:…・bid のどれかで書く"
        }
    }
}

// MARK: - 変換

public struct UnflattenError: Error, Equatable, Sendable { public var issues: [Issue] }

/// 平坦な形 → 入れ子（`RKTypeset.unflatten`）。1 つでも問題があれば変換せず、問題の一覧を投げる。
/// - patternRevs: 清書に渡した型の一覧（ID → 版）。`rev` は LLM に書かせず、ここから入れる。
public func unflatten(_ wire: WireDoc, eid: String, rid: String, chapterID: String?, patternRevs: [String: Int]) throws -> PrintDoc {
    var issues: [Issue] = []
    func bad(_ code: String, _ bid: String?, _ m: String) { issues.append(Issue(code, bid: bid, m)) }

    var sids = Set<String>()
    for s in wire.sections {
        if !sids.insert(s.sid).inserted { bad("sid.duplicate", nil, "節 \(s.sid) が 2 回ある") }
        if let p = s.patternRef, patternRevs[p] == nil { bad("pattern.unknown", nil, "節 \(s.sid) の pattern_ref「\(p)」は渡した型の一覧に無い") }
        if let st = s.headNumStyle, NumStyle(rawValue: st) == nil { bad("attr.value", nil, "節 \(s.sid) の head_num_style「\(st)」は \(WireSpec.numStyles.joined(separator: " / ")) のどれか") }
        if s.headText == nil, s.headNum != nil || s.headNumStyle != nil { bad("head", nil, "節 \(s.sid) は head_text が無いのに番号がある") }
    }

    var index: [String: Int] = [:]
    var kinds = [String?](repeating: nil, count: wire.blocks.count)   // 対応表のキー
    var depth = [Int](repeating: 0, count: wire.blocks.count)
    var children = [[(slot: String, at: Int)]](repeating: [], count: wire.blocks.count)

    for (i, b) in wire.blocks.enumerated() {
        if !WireSpec.isBid(b.bid) { bad("bid.format", b.bid, "bid は b と数字で書く") }
        if index[b.bid] != nil { bad("bid.duplicate", b.bid, "bid \(b.bid) が 2 回ある") } else { index[b.bid] = i }
        if !sids.contains(b.sid) { bad("sid.unknown", b.bid, "節 \(b.sid) が sections に無い") }

        if b.k != "part" && !Content.kinds.contains(b.k) { bad("k", b.bid, "知らないブロックの種類「\(b.k)」"); continue }

        // 親子
        if let parent = b.parent {
            guard let p = index[parent], p != i else { bad("parent", b.bid, "親 \(parent) が、これより前に無い"); continue }
            depth[i] = depth[p] + 1
            if depth[i] > WireSpec.maxAncestors { bad("depth", b.bid, "入れ子は、親をたどって \(WireSpec.maxAncestors) 段まで") }
            if wire.blocks[p].sid != b.sid { bad("parent.sid", b.bid, "親 \(parent) と節が違う") }
            guard let slot = b.slot else { bad("slot", b.bid, "parent があるのに slot が無い"); continue }
            guard let pk = kinds[p] else { continue }   // 親の側の問題は、もう出してある
            let parts = slot.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard let spec = WireSpec.table[pk]?.slots.first(where: { $0.name == parts[0] }) else {
                bad("slot", b.bid, "\(pk) の子に slot「\(slot)」は無い"); continue
            }
            let seen = children[p].filter { $0.slot == spec.name }.count
            switch spec.shape {
            case .indexed:
                guard parts.count == 2, (1...2).contains(parts[1].utf8.count), parts[1].utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }), let n = Int(parts[1]) else {
                    bad("slot", b.bid, "slot は「\(spec.name).番号」（番号は 2 桁まで）で書く"); continue
                }
                if n != seen { bad("slot.index", b.bid, "slot「\(slot)」の番号は \(seen) のはず（0 から始め、飛ばさない）") }
            case .single:
                if parts.count != 1 { bad("slot", b.bid, "slot「\(spec.name)」に番号は付けない"); continue }
                if seen > 0 { bad("slot.single", b.bid, "\(parent) の \(spec.name) が 2 つある") }
            case .group:
                if parts.count != 1 { bad("slot", b.bid, "slot「\(spec.name)」に番号は付けない"); continue }
            }
            if spec.shape == .group {
                if b.k == "part" || b.k == "title" { bad("slot.kind", b.bid, "\(spec.name) に \(b.k) は置けない"); continue }
                kinds[i] = b.k
            } else {
                if b.k != "part" { bad("slot.kind", b.bid, "\(spec.name) の子は part で書く"); continue }
                kinds[i] = "\(pk).\(spec.name)"
            }
            children[p].append((spec.name, i))
        } else {
            if b.slot != nil { bad("slot", b.bid, "parent が無いのに slot がある") }
            if b.k == "part" { bad("part", b.bid, "part は単独では使えない"); continue }
            kinds[i] = b.k
        }

        // 属性
        guard let key = kinds[i], let spec = WireSpec.table[key] else { continue }
        if !spec.usesSMD && !b.smd.isEmpty { bad("smd", b.bid, "\(key) の smd は空にする") }
        var count: [String: Int] = [:]
        for a in b.attrs {
            count[a.key, default: 0] += 1
            if a.key == "quote" {
                if a.value != "true" && a.value != "false" { bad("attr.value", b.bid, "quote は true か false で書く") }
                if a.value == "true" && !spec.quote { bad("quote", b.bid, "\(key) に quote は付けられない") }
                if a.value == "true" && b.src.isEmpty { bad("quote.src", b.bid, "quote には src が 1 つ以上要る") }
                continue
            }
            guard let at = spec.attrs.first(where: { $0.key == a.key }) else { bad("attr.key", b.bid, "\(key) に属性「\(a.key)」は無い"); continue }
            if a.value.isEmpty { if !at.allowsEmpty { bad("attr.empty", b.bid, "属性「\(a.key)」が空。無いときは書かない") } }
            else if let m = WireSpec.problem(a.value, at.kind) { bad("attr.value", b.bid, "属性「\(a.key)」の値「\(a.value)」: \(m)") }
        }
        for at in spec.attrs where at.required && count[at.key] == nil { bad("attr.missing", b.bid, "\(key) に属性「\(at.key)」が要る") }
        for (k, n) in count.sorted(by: { $0.key < $1.key }) where n > 1 {
            if k == "quote" || spec.attrs.first(where: { $0.key == k })?.repeats == false { bad("attr.repeat", b.bid, "属性「\(k)」は 1 回だけ") }
        }
    }

    // 子の数
    for (i, b) in wire.blocks.enumerated() {
        guard let key = kinds[i], let spec = WireSpec.table[key] else { continue }
        for s in spec.slots where s.required && !children[i].contains(where: { $0.slot == s.name }) {
            bad("slot.missing", b.bid, "\(key) に \(s.name) が要る")
        }
        if key == "figtable" {
            let cols = children[i].filter { $0.slot == "cols" }.count
            for c in children[i] where c.slot == "rows" {
                let r = wire.blocks[c.at]
                let cells = r.attrs.filter { $0.key == "cell" }.count, rel = r.attrs.filter { $0.key == "rel" }.count
                if cells != cols { bad("figtable.cells", r.bid, "cell は列の数（\(cols)）だけ要る。今は \(cells)") }
                if rel != 0 && rel != cols - 1 { bad("figtable.rel", r.bid, "rel は列の数 − 1（\(cols - 1)）だけ書くか、全部省く。今は \(rel)") }
            }
        }
    }
    guard issues.isEmpty else { throw UnflattenError(issues: issues) }

    // 組み立て（ここから先は、上の検査を通ったものだけ）
    func one(_ b: WireBlock, _ key: String) -> String? { b.attrs.first { $0.key == key }?.value }
    func all(_ b: WireBlock, _ key: String) -> [String] { b.attrs.filter { $0.key == key }.map(\.value) }
    func meta(_ b: WireBlock) -> Meta { Meta(b.bid, src: b.src, lineage: b.lineage, quote: one(b, "quote") == "true") }
    func kids(_ i: Int, _ slot: String) -> [Int] { children[i].filter { $0.slot == slot }.map(\.at) }
    func side(_ i: Int) -> PairSide {
        let b = wire.blocks[i]; return PairSide(meta(b), head: one(b, "head"), fig: one(b, "fig")!, caption: b.smd)
    }
    func end(_ i: Int) -> FigEnd { FigEnd(meta(wire.blocks[i]), fig: one(wire.blocks[i], "fig")!) }

    func build(_ i: Int) -> Block {
        let b = wire.blocks[i]
        let c: Content
        switch b.k {
        case "title": c = .title(text: b.smd)
        case "h": c = .h(Head(num: one(b, "num"), style: one(b, "num_style").flatMap(NumStyle.init), text: b.smd))
        case "p": c = .p(smd: b.smd)
        case "lead": c = .lead(sym: one(b, "sym")!, smd: b.smd)
        case "formula": c = .formula(tex: one(b, "tex")!, boxed: one(b, "boxed") == "true", label: one(b, "label"))
        case "fig":
            c = .fig(Fig(ref: one(b, "ref")!, size: FigSize(rawValue: one(b, "size")!)!, side: one(b, "side").flatMap(FigSide.init) ?? .center,
                         wrap: one(b, "wrap") == "true", caption: b.smd, labels: all(b, "label")))
        case "figtable":
            c = .figtable(cols: kids(i, "cols").map { FigCol(meta(wire.blocks[$0]), head: wire.blocks[$0].smd, fig: one(wire.blocks[$0], "fig")) },
                          rows: kids(i, "rows").map {
                              let r = wire.blocks[$0]; return TableRow(meta(r), head: r.smd, cells: all(r, "cell"), rel: all(r, "rel"))
                          })
        case "cases":
            c = .cases(kids(i, "items").map {
                let t = wire.blocks[$0]
                return CaseItem(meta(t), label: one(t, "label")!, cond: one(t, "cond")!, smd: t.smd, fig: one(t, "fig"), result: one(t, "result"))
            })
        case "strip":
            c = .strip(frames: kids(i, "frames").map {
                let t = wire.blocks[$0]; return StripFrame(meta(t), label: one(t, "label"), fig: one(t, "fig")!, caption: t.smd)
            }, arrow: one(b, "arrow"), after: kids(i, "after").map(build))
        case "pair": c = .pair(left: side(kids(i, "left")[0]), right: side(kids(i, "right")[0]), bracket: b.smd)
        case "linked": c = .linked(a: end(kids(i, "a")[0]), b: end(kids(i, "b")[0]), kind: LinkKind(rawValue: one(b, "link_kind")!)!, label: b.smd)
        case "callout": c = .callout(label: one(b, "label"), smd: b.smd, leaderTo: one(b, "leader_to"))
        case "ref": c = .ref(label: one(b, "label")!, blocks: kids(i, "blocks").map(build))
        case "steps": c = .steps(kids(i, "items").map { StepItem(meta(wire.blocks[$0]), label: one(wire.blocks[$0], "label")!, smd: wire.blocks[$0].smd) })
        case "example":
            c = .example(problem: b.smd, keyMarks: all(b, "key_mark"), solutions: kids(i, "solutions").map {
                Solution(meta(wire.blocks[$0]), label: one(wire.blocks[$0], "label")!, blocks: kids($0, "blocks").map(build))
            })
        case "list": c = .list(kids(i, "items").map { ListItem(meta(wire.blocks[$0]), smd: wire.blocks[$0].smd) })
        case "space": c = .space(h: WireSpec.number(one(b, "h")!)!)
        case "keep": c = .keep(ref: one(b, "ref")!)
        case "figslot": c = .figslot(w: WireSpec.number(one(b, "w")!)!, h: WireSpec.number(one(b, "h")!)!, hint: b.smd)
        default: c = .link(to: one(b, "to")!, smd: b.smd)
        }
        return Block(meta(b), c)
    }

    let sections = wire.sections.map { s in
        Section(sid: s.sid, pattern: s.patternRef.map { PatternRef(id: $0, rev: patternRevs[$0]!) },
                head: s.headText.map { Head(num: s.headNum, style: s.headNumStyle.flatMap(NumStyle.init), text: $0) },
                blocks: wire.blocks.indices.filter { wire.blocks[$0].parent == nil && wire.blocks[$0].sid == s.sid }.map(build))
    }
    return PrintDoc(eid: eid, rid: rid, chapterID: chapterID, sections: sections, unused: wire.unused)
}

/// 入れ子 → 平坦な形（`RKTypeset.flatten`）。前の版を LLM に見せるときに使う。
public func flatten(_ doc: PrintDoc) -> WireDoc {
    var out: [WireBlock] = []
    for s in doc.sections { flatten(s.blocks, sid: s.sid, parent: nil, slot: nil, into: &out) }
    return WireDoc(sections: doc.sections.map {
        WireSection(sid: $0.sid, patternRef: $0.pattern?.id, headNum: $0.head?.num, headNumStyle: $0.head?.style?.rawValue, headText: $0.head?.text)
    }, blocks: out, unused: doc.unused)
}

private func flatten(_ blocks: [Block], sid: String, parent: String?, slot: String?, into out: inout [WireBlock]) {
    for b in blocks {
        var smd = "", attrs: [WireAttr] = []
        func add(_ m: Meta, _ k: String, _ parent: String?, _ slot: String?, _ smd: String, _ attrs: [WireAttr]) {
            out.append(WireBlock(bid: m.bid, sid: sid, parent: parent, slot: slot, k: k, smd: smd,
                                 attrs: attrs + (m.quote ? [WireAttr("quote", "true")] : []), src: m.src, lineage: m.lineage))
        }
        func put(_ key: String, _ v: String?) { if let v { attrs.append(WireAttr(key, v)) } }
        func opt(_ key: String, _ v: String?) -> [WireAttr] { v.map { [WireAttr(key, $0)] } ?? [] }
        func own() { add(b.meta, b.k, parent, slot, smd, attrs) }

        switch b.content {
        case .title(let t): smd = t; own()
        case .h(let h): smd = h.text; put("num", h.num); put("num_style", h.style?.rawValue); own()
        case .p(let s): smd = s; own()
        case .lead(let sym, let s): smd = s; put("sym", sym); own()
        case .formula(let tex, let boxed, let label): put("tex", tex); if boxed { put("boxed", "true") }; put("label", label); own()
        case .fig(let f):
            smd = f.caption; put("ref", f.ref); put("size", f.size.rawValue); put("side", f.side.rawValue)
            if f.wrap { put("wrap", "true") }
            for l in f.labels { put("label", l) }
            own()
        case .figtable(let cols, let rows):
            own()
            for (i, c) in cols.enumerated() { add(c.meta, "part", b.bid, "cols.\(i)", c.head, opt("fig", c.fig)) }
            for (i, r) in rows.enumerated() {
                add(r.meta, "part", b.bid, "rows.\(i)", r.head, r.cells.map { WireAttr("cell", $0) } + r.rel.map { WireAttr("rel", $0) })
            }
        case .cases(let items):
            own()
            for (i, c) in items.enumerated() {
                add(c.meta, "part", b.bid, "items.\(i)", c.smd, [WireAttr("label", c.label), WireAttr("cond", c.cond)] + opt("fig", c.fig) + opt("result", c.result))
            }
        case .strip(let frames, let arrow, let after):
            put("arrow", arrow); own()
            for (i, f) in frames.enumerated() { add(f.meta, "part", b.bid, "frames.\(i)", f.caption, opt("label", f.label) + [WireAttr("fig", f.fig)]) }
            flatten(after, sid: sid, parent: b.bid, slot: "after", into: &out)
        case .pair(let l, let r, let bracket):
            smd = bracket; own()
            add(l.meta, "part", b.bid, "left", l.caption, opt("head", l.head) + [WireAttr("fig", l.fig)])
            add(r.meta, "part", b.bid, "right", r.caption, opt("head", r.head) + [WireAttr("fig", r.fig)])
        case .linked(let x, let y, let kind, let label):
            smd = label; put("link_kind", kind.rawValue); own()
            add(x.meta, "part", b.bid, "a", "", [WireAttr("fig", x.fig)])
            add(y.meta, "part", b.bid, "b", "", [WireAttr("fig", y.fig)])
        case .callout(let label, let s, let to): smd = s; put("label", label); put("leader_to", to); own()
        case .ref(let label, let blocks):
            put("label", label); own()
            flatten(blocks, sid: sid, parent: b.bid, slot: "blocks", into: &out)
        case .steps(let items):
            own()
            for (i, t) in items.enumerated() { add(t.meta, "part", b.bid, "items.\(i)", t.smd, [WireAttr("label", t.label)]) }
        case .example(let problem, let marks, let solutions):
            smd = problem; for m in marks { put("key_mark", m) }; own()
            for (i, s) in solutions.enumerated() {
                add(s.meta, "part", b.bid, "solutions.\(i)", "", [WireAttr("label", s.label)])
                flatten(s.blocks, sid: sid, parent: s.meta.bid, slot: "blocks", into: &out)
            }
        case .list(let items):
            own()
            for (i, t) in items.enumerated() { add(t.meta, "part", b.bid, "items.\(i)", t.smd, []) }
        case .space(let h): put("h", WireSpec.format(h)); own()
        case .keep(let ref): put("ref", ref); own()
        case .figslot(let w, let h, let hint): smd = hint; put("w", WireSpec.format(w)); put("h", WireSpec.format(h)); own()
        case .link(let to, let s): smd = s; put("to", to); own()
        }
    }
}
