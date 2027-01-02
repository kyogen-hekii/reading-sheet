import Foundation

/// 本の本文（blocks.jsonl の 1 行。検証に要る項目だけ）。
public struct BookRow: Codable, Equatable, Sendable {
    public struct Key: Codable, Equatable, Hashable, Sendable {
        public var seq: Int, idx: Int
        public init(seq: Int, idx: Int) { self.seq = seq; self.idx = idx }
    }
    public var seq: Int, idx: Int, text: String?, cont: [Key]?
    public init(seq: Int, idx: Int, text: String?, cont: [Key]? = nil) { self.seq = seq; self.idx = idx; self.text = text; self.cont = cont }

    /// URI → 本文。ページをまたぐ段落は、続きを間に何も入れずにつなぐ（§6.8 の手順 1）。
    public static func texts(bookID: String, _ rows: [BookRow]) -> [String: String] {
        let byKey = Dictionary(rows.map { (Key(seq: $0.seq, idx: $0.idx), $0.text ?? "") }, uniquingKeysWith: { a, _ in a })
        return Dictionary(rows.map { r in
            ("kocr://\(bookID)/b/\(r.seq)-\(r.idx)", (r.text ?? "") + (r.cont ?? []).map { byKey[$0] ?? "" }.joined())
        }, uniquingKeysWith: { a, _ in a })
    }
}

/// 検証で照らし合わせるもの（清書に渡した材料）。
public struct ValidationRefs: Sendable {
    /// 本のブロックの URI → 本文。
    public var bookText: [String: String]
    /// 本の図・章・ページの URI。
    public var bookURIs: Set<String>
    /// シートのオブジェクトの oid。
    public var objects: Set<String>
    /// 渡した拾いの oid。
    public var picks: Set<String>
    /// 渡した型（ID → 版）。
    public var patterns: [String: Int]
    /// 前の版にあった bid。
    public var previousBids: Set<String>
    /// 残すか織り込むかしなければならないもの（固定された問答、手書きの付いた問答、会話の結論）の oid。
    public var mustKeep: Set<String>
    public var limits: Limits

    /// 上限。設計に数値が無いので仮の値（NOTES の「要判断」）。
    public struct Limits: Sendable {
        public var sections = 60, nodes = 600, charsPerField = 2_000, charsTotal = 30_000
        public init() {}
    }

    public init(bookText: [String: String] = [:], bookURIs: Set<String> = [], objects: Set<String> = [], picks: Set<String> = [],
                patterns: [String: Int] = [:], previousBids: Set<String> = [], mustKeep: Set<String> = [], limits: Limits = Limits()) {
        self.bookText = bookText; self.bookURIs = bookURIs; self.objects = objects; self.picks = picks
        self.patterns = patterns; self.previousBids = previousBids; self.mustKeep = mustKeep; self.limits = limits
    }
}

/// 印刷層の検証（`RKTypeset.validate`。§6.8 の 2）。`error` が 1 つでもあれば採用しない。
public func validate(_ doc: PrintDoc, refs: ValidationRefs) -> [Issue] {
    var out: [Issue] = []
    func bad(_ code: String, _ bid: String?, _ m: String) { out.append(Issue(code, bid: bid, m)) }
    let nodes = doc.nodes
    let bids = Set(nodes.map(\.meta.bid))

    // 形: 平坦な形に直して、変換と同じ検査に掛ける（検査の規則を 1 か所に保つ）
    let revs = Dictionary(doc.sections.compactMap { $0.pattern.map { ($0.id, $0.rev) } }, uniquingKeysWith: { a, _ in a })
    do { _ = try unflatten(flatten(doc), eid: doc.eid, rid: doc.rid, chapterID: doc.chapterID, patternRevs: revs) }
    catch let e as UnflattenError { out += e.issues }
    catch { bad("shape", nil, "\(error)") }

    for s in doc.sections {
        guard let p = s.pattern else { continue }
        if let rev = refs.patterns[p.id] {
            if rev != p.rev { bad("pattern.rev", nil, "節 \(s.sid) の型 \(p.id) の版は \(rev) のはずが \(p.rev)") }
        } else { bad("pattern.unknown", nil, "節 \(s.sid) の型 \(p.id) は渡した一覧に無い") }
    }

    // 参照の実在
    func check(_ ref: String, _ bid: String?, _ what: String) {
        if ref.hasPrefix("obj:") {
            if !refs.objects.contains(String(ref.dropFirst(4))) { bad("ref.missing", bid, "\(what)「\(ref)」のオブジェクトが無い") }
        } else if ref.hasPrefix("kocr://") {
            let source = FigureRef.unpin(ref)
            if refs.bookText[source] == nil && !refs.bookURIs.contains(source) { bad("ref.missing", bid, "\(what)「\(ref)」が本に無い") }
        } else if WireSpec.isBid(ref) {
            if !bids.contains(ref) { bad("ref.missing", bid, "\(what)「\(ref)」がこの版に無い") }
        } else if !ref.hasPrefix("rs://") { bad("ref.form", bid, "\(what)「\(ref)」の書き方が違う") }
    }
    func eachBlock(_ list: [Block], _ f: (Block) -> Void) {
        for b in list {
            f(b)
            switch b.content {
            case .strip(_, _, let after): eachBlock(after, f)
            case .ref(_, let bs): eachBlock(bs, f)
            case .example(_, _, let sols): for s in sols { eachBlock(s.blocks, f) }
            default: break
            }
        }
    }
    var kept = Set<String>()
    for s in doc.sections {
        eachBlock(s.blocks) { b in
            switch b.content {
            case .keep(let r):
                check(r, b.bid, "keep")
                if !kept.insert(String(r.dropFirst(4))).inserted { bad("keep.duplicate", b.bid, "「\(r)」を 2 か所に置いている") }
            case .link(let to, _): check(to, b.bid, "リンク先")
            case .callout(_, _, let to?): check(to, b.bid, "引出線の先")
            case .example(let problem, let marks, _):
                var t = SMDText(problem)
                for m in t.box(marks) { out.append(Issue(.warning, "example.key_mark", bid: b.bid, "囲む語「\(m)」が問題文に無い")) }
            default: break
            }
        }
    }

    var used = Set<String>(), total = 0
    for n in nodes {
        let bid = n.meta.bid
        for f in n.figs { check(f, bid, "図") }
        for u in n.meta.src {
            if !u.hasPrefix("kocr://") { bad("src.form", bid, "src「\(u)」は kocr://… で書く") } else { check(u, bid, "出典") }
        }
        for l in n.meta.lineage {
            if WireSpec.isBid(l) {
                if !refs.previousBids.contains(l) { bad("lineage", bid, "系譜の「\(l)」が前の版に無い") }
            } else if l.hasPrefix("pick:") {
                used.insert(l)
                if !refs.picks.contains(String(l.dropFirst(5))) { bad("lineage", bid, "系譜の「\(l)」は渡した拾いに無い") }
            } else if let c = l.firstIndex(of: ":"), ["qa", "concl", "obj"].contains(String(l[..<c])) {
                let oid = String(l[l.index(after: c)...])
                used.insert(oid)
                if !refs.objects.contains(oid) { bad("lineage", bid, "系譜の「\(l)」のオブジェクトが無い") }
            } else { bad("lineage", bid, "系譜の「\(l)」の書き方が違う（pick:… / qa:… / concl:… / obj:… / 前の版の bid）") }
        }

        // 文
        if n.main.isEmpty, ["title", "p", "lead", "callout", "link", "example", "steps.items", "list.items"].contains(n.kind) {
            bad("text.empty", bid, "\(n.kind) の文が空")
        }
        for f in [n.main] + n.others {
            total += f.unicodeScalars.count
            if f.unicodeScalars.count > refs.limits.charsPerField { bad("limit.chars", bid, "1 つの文は \(refs.limits.charsPerField) 字まで") }
            for p in SMDText(f).problems { bad("smd", bid, p) }
        }

        // 原文の一致
        guard n.meta.quote, !n.meta.src.isEmpty else { continue }
        let t = SMDText(n.main)
        if t.hasVoice { bad("quote.voice", bid, "引用に語り {{v:…}} が入っている"); continue }
        let source = quoteNormalized(n.meta.src.map { refs.bookText[$0] ?? "" }.joined())
        let mine = quoteNormalized(t.quotable)
        if mine.isEmpty || find(mine, in: source) == nil {
            bad("quote.mismatch", bid, "引用が本文と一致しない（途中を省くときは、ブロックを分ける）")
        }
    }

    // 保全
    for oid in refs.mustKeep.sorted() where !kept.contains(oid) && !used.contains(oid) {
        bad("keep.missing", nil, "obj:\(oid) が、keep でも系譜でも残されていない")
    }
    let unused = Set(doc.unused)
    for p in refs.picks.sorted() where !used.contains("pick:\(p)") && !unused.contains("pick:\(p)") {
        out.append(Issue(.warning, "pick.dropped", "拾い pick:\(p) が、使われておらず unused にも無い"))
    }
    for u in doc.unused {
        if !u.hasPrefix("pick:") || !refs.picks.contains(String(u.dropFirst(5))) { bad("unused", nil, "unused の「\(u)」は渡した拾いに無い") }
        else if used.contains(u) { bad("unused", nil, "「\(u)」は使われているのに unused にもある") }
    }

    if doc.sections.count > refs.limits.sections { bad("limit.sections", nil, "節は \(refs.limits.sections) まで") }
    if nodes.count > refs.limits.nodes { bad("limit.nodes", nil, "ブロックと要素は合わせて \(refs.limits.nodes) まで") }
    if total > refs.limits.charsTotal { bad("limit.chars", nil, "全体で \(refs.limits.charsTotal) 字まで") }
    return out
}
