import Foundation

/// 付け替えの対象（ストロークかオブジェクト）。
public struct AnchoredItem: Equatable, Sendable {
    public enum ID: Hashable, Sendable { case stroke(String), object(String) }
    public var id: ID
    public var anchor: Anchor
    /// 書き始めと書き終わりの時刻（秒）。まとまりの判定に使う（ストロークだけ）。
    public var start: Double, end: Double
    /// 原点から見た外接矩形（ローカル変形を掛けた後）。
    public var bounds: Rect
    public init(_ id: ID, _ anchor: Anchor, start: Double = 0, end: Double = 0, bounds: Rect = Rect(0, 0, 0, 0)) {
        self.id = id; self.anchor = anchor; self.start = start; self.end = end; self.bounds = bounds
    }
}

/// 版のあいだの系譜。
public struct Lineage: Equatable, Sendable {
    var entries: [String: [String]] = [:]
    var oldSources: [String: [String]] = [:], newSources: [String: [String]] = [:]
    public init(old: PrintDoc, new: PrintDoc) {
        for n in old.nodes { oldSources[n.meta.bid] = n.meta.src + n.figs.map(FigureRef.unpin) }
        for n in new.nodes { newSources[n.meta.bid] = n.meta.src + n.figs.map(FigureRef.unpin); entries[n.meta.bid] = n.meta.lineage }
    }
}

/// 付け替えが出す op。JSON は §4.5 のペイロードと同じ。
public enum ReanchorOp: Equatable, Sendable, Encodable {
    public struct Item: Equatable, Sendable, Encodable { public var sid: String, anchor: Anchor }
    case inkAnchor([Item])
    case objSet(oid: String, anchor: Anchor)

    public func encode(to e: Encoder) throws {
        var w = Writer(e)
        switch self {
        case .inkAnchor(let items): try w.req("op", "ink.anchor"); try w.req("items", items)
        case .objSet(let oid, let a): try w.req("op", "obj.set"); try w.req("oid", oid); try w.req("set", ["anchor": a])
        }
    }
}

public struct Orphan: Equatable, Sendable { public var id: AnchoredItem.ID, from: AnchorSource }

/// まとまりの判定（§7.7 の 3）。距離は設計に数値が無いので仮の値（NOTES の「要判断」）。
public enum Grouping { public static let seconds = 2.0, distance = 24.0 }

/// 前の版に付いていた手書きとオブジェクトを、新しい版に付け替える（`RKTypeset.reanchor`。§7.7）。
/// 点列とローカル変形には触らず、`ink.anchor` と `obj.set` だけを出す。前の版に付いていないもの（自由領域など）には何も出さない。
public func reanchor(_ strokes: [AnchoredItem], oldLayout: RegionLayout, newLayout: RegionLayout, lineage: Lineage) -> (ops: [ReanchorOp], orphans: [Orphan]) {
    let r = Reanchorer(old: oldLayout, new: newLayout, lineage: lineage)
    var ink: [ReanchorOp.Item] = [], objects: [(String, Anchor)] = [], orphans: [Orphan] = []
    var marginY = 0.0

    for group in r.groups(strokes.filter { $0.anchor.eid == oldLayout.eid }) {
        let lead = group[0]
        var target = Anchor.region(rid: newLayout.rid, band: .margin, x: 0, y: 0, eid: newLayout.eid, from: nil)
        var found = false
        if case .object(let oid) = lead.id, let k = newLayout.blocks.first(where: { $0.kind == "keep" && $0.figureRef == "obj:\(oid)" }) {
            target = .block(rid: newLayout.rid, eid: newLayout.eid, bid: k.bid, dx: 0, dy: 0, fig: nil); found = true
        } else if let t = r.destination(lead.anchor) { target = t; found = true }

        let o0 = oldLayout.origin(of: lead.anchor)?.o
        // 余白置き場では、まとまりの外接矩形の左上を (0, marginY) に合わせる
        let boxes = group.map { i -> Rect in
            let o = oldLayout.origin(of: i.anchor)?.o ?? o0 ?? Point(0, 0)
            return i.bounds.offset(o.x - (o0?.x ?? 0), o.y - (o0?.y ?? 0))
        }
        let whole = boxes.dropFirst().reduce(boxes[0]) { $0.union($1) }

        for item in group {
            let o = oldLayout.origin(of: item.anchor)
            let dx = o.map { $0.o.x - o0!.x } ?? 0, dy = o.map { $0.o.y - o0!.y } ?? 0
            var a = target
            switch target {
            case .block(let rid, let eid, let bid, let x, let y, let fig):
                if var f = fig {
                    if item.id != lead.id, case .block(_, _, let ob, _, _, _) = lead.anchor, let of = oldLayout.block(ob)?.figure, of.w > 0, of.h > 0, let o {
                        f = FigPoint(u: (o.o.x - of.x) / of.w, v: (o.o.y - of.y) / of.h, fw: of.w / o.scale)
                        // 同じ図に付いていたものは、元の値をそのまま引き継ぐ（割り算の端数を入れない）
                        if case .block(_, _, ob, _, _, let own?) = item.anchor { f = own }
                    }
                    a = .block(rid: rid, eid: eid, bid: bid, dx: x + dx, dy: y + dy, fig: f)
                } else { a = .block(rid: rid, eid: eid, bid: bid, dx: x + dx, dy: y + dy, fig: nil) }
            case .text(let rid, let eid, let bid, let range, let q, let x, let y):
                a = .text(rid: rid, eid: eid, bid: bid, r: range, q: q, dx: x + dx, dy: y + dy)
            default:
                let from = r.source(item.anchor)
                a = .region(rid: newLayout.rid, band: .margin, x: dx - whole.x, y: marginY + dy - whole.y, eid: newLayout.eid, from: from)
                orphans.append(Orphan(id: item.id, from: from))
            }
            switch item.id {
            case .stroke(let sid): ink.append(.init(sid: sid, anchor: a))
            case .object(let oid): objects.append((oid, a))
            }
        }
        if !found { marginY += snap(whole.h) + 12 }
    }
    ink.sort { $0.sid < $1.sid }
    objects.sort { $0.0 < $1.0 }
    return ((ink.isEmpty ? [] : [.inkAnchor(ink)]) + objects.map { .objSet(oid: $0.0, anchor: $0.1) }, orphans)
}

private struct Reanchorer {
    let old: RegionLayout, new: RegionLayout, lineage: Lineage

    /// 書いた順にたどり、2 秒以内に近くで書いたものを 1 つにまとめる。オブジェクトは 1 つずつ。
    func groups(_ items: [AnchoredItem]) -> [[AnchoredItem]] {
        func key(_ i: AnchoredItem) -> String { switch i.id { case .stroke(let s): "s" + s; case .object(let o): "o" + o } }
        func box(_ i: AnchoredItem) -> Rect? { old.origin(of: i.anchor).map { i.bounds.offset($0.o.x, $0.o.y) } }
        var out: [[AnchoredItem]] = [], last: (end: Double, box: Rect)?
        for i in items.sorted(by: { ($0.start, key($0)) < ($1.start, key($1)) }) {
            guard case .stroke = i.id else { continue }
            let b = box(i)
            if let l = last, let b, i.start - l.end <= Grouping.seconds, b.distance(to: l.box) <= Grouping.distance {
                out[out.count - 1].append(i); last = (max(l.end, i.end), l.box.union(b))
            } else { out.append([i]); last = b.map { (i.end, $0) } }
        }
        for i in items.sorted(by: { key($0) < key($1) }) { if case .object = i.id { out.append([i]) } }
        return out
    }

    func source(_ a: Anchor) -> AnchorSource {
        switch a {
        case .block(_, let e, let b, _, _, _): AnchorSource(eid: e, bid: b)
        case .text(_, let e, let b, _, let q, _, _): AnchorSource(eid: e, bid: b, q: q)
        case .region(_, _, _, _, let e, let from): from ?? AnchorSource(eid: e ?? old.eid, bid: "")
        case .object(let oid, _, _, _): AnchorSource(eid: old.eid, bid: oid)
        }
    }

    func block(_ bid: String, _ dx: Double, _ dy: Double, _ fig: FigPoint?) -> Anchor {
        .block(rid: new.rid, eid: new.eid, bid: bid, dx: dx, dy: dy, fig: fig)
    }

    func destination(_ a: Anchor) -> Anchor? {
        switch a {
        case .block(_, _, let bid, let dx, let dy, let fig):
            let c = heirs(of: bid)
            // 図に付いた手書きは、図を持つ行き先を先に選ぶ
            if fig != nil, let f = c.first(where: { $0.figure != nil }) { return block(f.bid, dx, dy, fig) }
            return c.first.map { block($0.bid, dx, dy, nil) }
        case .text(_, _, let bid, let r, let q, let dx, let dy):
            func hit(_ b: BlockFrame, _ at: Range<Int>) -> Anchor {
                .text(rid: new.rid, eid: new.eid, bid: b.bid, r: at, q: Array(Scalars(b.text)[at]).string, dx: dx, dy: dy)
            }
            let c = heirs(of: bid)
            let key = Scalars(q)
            if !key.isEmpty {
                // 引き継いだブロックの中 → 同じ節 → リージョン全体
                for b in c { if let at = nearest(key, Scalars(b.text), b.bid == bid ? r.lowerBound : 0) { return hit(b, at) } }
                let sid = old.block(bid)?.sid
                for b in new.blocks.filter({ $0.sid == sid }) + new.blocks { if let at = nearest(key, Scalars(b.text), 0) { return hit(b, at) } }
                for b in c + new.blocks { if let at = normalized(key, Scalars(b.text)) { return hit(b, at) } }
                if key.count >= 4 {
                    var best: (score: Double, block: BlockFrame, at: Range<Int>)?
                    for b in c + new.blocks {
                        if let m = similar(key, Scalars(b.text)), m.score >= 0.8, m.score > best?.score ?? 0 { best = (m.score, b, m.at) }
                    }
                    if let best { return hit(best.block, best.at) }
                }
            }
            // 語はもう無いが、ブロックは引き継がれている: 元の位置関係のままブロックに付ける
            guard let b = c.first, let o = old.origin(of: a)?.o, let f = old.block(bid)?.frame else { return nil }
            return block(b.bid, o.x - f.x, o.y - f.y, nil)
        case .region, .object: return nil
        }
    }

    /// 旧 bid の行き先の候補: 同じ bid → 系譜に旧 bid を含む → 同じ出典を持つ（どれも読む順）。
    func heirs(of bid: String) -> [BlockFrame] {
        let src = Set(lineage.oldSources[bid] ?? [])
        let same = new.blocks.filter { $0.bid == bid }
        let line = new.blocks.filter { $0.bid != bid && (lineage.entries[$0.bid] ?? []).contains(bid) }
        let shared = new.blocks.filter { b in
            b.bid != bid && !line.contains { $0.bid == b.bid } && (lineage.newSources[b.bid] ?? []).contains { src.contains($0) }
        }
        return same + line + shared
    }

    /// 完全一致。いくつもあれば、元の位置に近いもの。
    func nearest(_ key: Scalars, _ text: Scalars, _ near: Int) -> Range<Int>? {
        var best: Int?, from = 0
        while let at = find(key, in: text, from: from) {
            if best == nil || abs(at - near) < abs(best! - near) { best = at }
            from = at + 1
        }
        return best.map { $0..<($0 + key.count) }
    }

    /// 正規化（NFKC、空白、ルビ）した一致。ルビは表示の文字列に入っていないので、`q` の側の `《…》` だけを外す。
    func normalized(_ key: Scalars, _ text: Scalars) -> Range<Int>? {
        func fold(_ s: Scalars) -> (Scalars, [Int]) {
            var out: Scalars = [], at: [Int] = [], i = 0
            while i < s.count {
                var j = i + 1
                while j < s.count, Kinsoku.isCombining(s[j]) { j += 1 }
                for u in Array(s[i..<j]).string.precomposedStringWithCompatibilityMapping.unicodeScalars where !u.properties.isWhitespace { out.append(u); at.append(i) }
                i = j
            }
            return (out, at + [s.count])
        }
        var k = key
        if let a = k.firstIndex(of: "《"), let b = k.lastIndex(of: "》"), a < b { k.removeSubrange(a...b) }
        k.removeAll { $0 == "｜" }
        let (fk, _) = fold(k), (ft, map) = fold(text)
        guard let at = find(fk, in: ft) else { return nil }
        let start = map[at]
        // 終わりは、最後の文字の次の文字の始まり
        let lastAt = map[at + fk.count - 1]
        let end = map[(at + fk.count - 1)...].first { $0 > lastAt } ?? text.count
        return start..<end
    }

    /// いちばん似ている部分（編集距離）。類似度 = 1 − 距離 ÷ 文字数。
    func similar(_ key: Scalars, _ text: Scalars) -> (score: Double, at: Range<Int>)? {
        guard !key.isEmpty, !text.isEmpty else { return nil }
        // 行 = key、列 = text。どの位置からでも始められるように、先頭の行は 0。
        var cost = [Int](repeating: 0, count: text.count + 1), from = Array(0...text.count)
        for i in 1...key.count {
            var diag = cost[0], diagFrom = from[0]
            cost[0] = i
            for j in 1...text.count {
                let sub = diag + (key[i - 1] == text[j - 1] ? 0 : 1), del = cost[j] + 1, ins = cost[j - 1] + 1
                let subFrom = diagFrom
                diag = cost[j]; diagFrom = from[j]
                if sub <= del && sub <= ins { cost[j] = sub; from[j] = subFrom }
                else if del <= ins { cost[j] = del }
                else { cost[j] = ins; from[j] = from[j - 1] }
            }
        }
        var end = 0
        for j in 0...text.count where cost[j] < cost[end] { end = j }
        guard from[end] < end else { return nil }
        return (1 - Double(cost[end]) / Double(key.count), from[end]..<end)
    }
}
