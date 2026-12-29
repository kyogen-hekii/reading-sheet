import Foundation

/// 印刷の流れを組む（`RKTypeset.layout`。DESIGN.md §3.4・§4.11 の 2）。LLM も乱数も時刻も使わない純関数。
///
/// - width: 用紙の幅。左右の余白は `styles.page` から引く。
/// - resources: 図とカードの大きさ、文字の寸法。§3.4 の引数には無いので省略できるようにした。
public func layout(_ doc: PrintDoc, styles: Styles = .provisional, width: Double? = nil, inserts: [Insert] = [], overrides: [Override] = [],
                   resources: LayoutResources = LayoutResources()) -> RegionLayout {
    let styles = styles.onGrid()
    var e = Engine(styles: styles, resources: resources, inserts: inserts, overrides: overrides)
    return e.run(doc, width: snap(width ?? styles.page.width))
}

/// 読む幅で開く（`RKTypeset.focusLayout`。§5.1.3）: 1 つの節を、その幅の 1 段に流し直す。
public func focusLayout(_ section: Section, width: Double, styles: Styles = .provisional, eid: String = "", rid: String = "",
                        resources: LayoutResources = LayoutResources()) -> RegionLayout {
    var s = section
    func stack(_ b: Block) -> Block {
        var b = b
        switch b.content {
        case .fig(var f): f.size = .full; f.side = .center; f.wrap = false; b.content = .fig(f)
        case .strip(let fr, let a, let after): b.content = .strip(frames: fr, arrow: a, after: after.map(stack))
        case .ref(let l, let bs): b.content = .ref(label: l, blocks: bs.map(stack))
        case .example(let p, let m, let sols): b.content = .example(problem: p, keyMarks: m, solutions: sols.map { var t = $0; t.blocks = t.blocks.map(stack); return t })
        default: break
        }
        return b
    }
    s.blocks = s.blocks.map(stack)
    return layout(PrintDoc(eid: eid, rid: rid, chapterID: nil, sections: [s]), styles: styles.focused(), width: width, resources: resources)
}

private struct Engine {
    let styles: Styles
    let resources: LayoutResources
    let breaker: LineBreaker
    let overrides: [String: Override]
    var pending: [String: [Insert]] = [:]
    var tail: [Insert] = []
    var head: [Insert] = []

    var frames: [BlockFrame] = []
    var shapes: [Shape] = []
    var placed: [InsertFrame] = []
    var issues: [Issue] = []
    var leaders: [(from: Int, box: Rect, to: String)] = []

    init(styles: Styles, resources: LayoutResources, inserts: [Insert], overrides: [Override]) {
        self.styles = styles; self.resources = resources
        breaker = LineBreaker(styles: styles, metrics: resources.metrics)
        self.overrides = Dictionary(overrides.map { ($0.bid, $0) }, uniquingKeysWith: { $1 })
        // 渡された順番によらないように並べる
        for i in inserts.sorted(by: { ($0.hlc, $0.iid) < ($1.hlc, $1.iid) }) {
            if let a = i.after { pending[a, default: []].append(i) } else { head.append(i) }
        }
    }

    mutating func run(_ doc: PrintDoc, width: Double) -> RegionLayout {
        let known = Set(doc.nodes.map(\.meta.bid))
        for (bid, list) in pending.sorted(by: { $0.key < $1.key }) where !known.contains(bid) {
            issues.append(Issue(.warning, "insert.after", bid: bid, "差し込み先の \(bid) が無いので、流れの末尾に置いた"))
            tail += list; pending[bid] = nil
        }
        tail.sort { ($0.hlc, $0.iid) < ($1.hlc, $1.iid) }
        for o in overrides.keys.sorted() where !known.contains(o) { issues.append(Issue(.warning, "override.bid", bid: o, "微調整の対象 \(o) が無い")) }

        var flow = Flow(x: styles.page.marginLeft, width: max(1, width - styles.page.marginLeft - styles.page.marginRight), y: 0)
        put(head, after: nil, &flow)
        var sections: [SectionFrame] = []
        for s in doc.sections {
            flow.clear()
            if flow.y > 0 { flow.y += styles.gap.section }
            let top = flow.y
            var headFrame: BlockFrame?
            if let h = s.head {
                let n = open("", "head", nil, s.sid)
                heading(n, h, &flow)
                headFrame = frames.removeLast()
            }
            blocks(s.blocks, sid: s.sid, parent: nil, &flow, first: s.head == nil)
            flow.clear()
            sections.append(SectionFrame(sid: s.sid, frame: Rect(flow.x, top, flow.width, flow.y - top), head: headFrame))
        }
        put(tail, after: nil, &flow)
        flow.clear()
        connectLeaders()
        return RegionLayout(engine: RegionLayout.engine, eid: doc.eid, rid: doc.rid, width: width, height: flow.y, sections: sections,
                            blocks: frames, inserts: placed, shapes: shapes, issues: issues)
    }

    // MARK: 流れ

    private func gap(before k: String) -> Double {
        switch k {
        case "h", "title": styles.gap.heading
        case "lead", "list": styles.gap.lead
        case "p", "link", "formula", "space", "keep": styles.gap.block
        default: styles.gap.figure
        }
    }

    private mutating func blocks(_ list: [Block], sid: String, parent: String?, _ flow: inout Flow, first: Bool) {
        var first = first
        for b in list {
            let extra = snap(overrides[b.bid]?.dy ?? 0)
            if case .fig(let f) = adjusted(b).content, wraps(f, flow) {
                // 回り込みの図は横に浮かせる。流れの高さも、次のブロックとの間隔も使わない。
                // 同じ側に続くときは下に積む（実物 H2 p.1 の右カラム）。反対側なら、前の図の下から。
                if !flow.floats.allSatisfy({ $0.left == (f.side == .left) }) { flow.clear() }
                let y = flow.y + max(0, (first ? 0 : styles.gap.block) + extra)
                fig(open(b.bid, b.k, parent, sid), f, &flow, at: max(y, flow.floats.map(\.rect.maxY).max() ?? y), floating: true)
                flushInserts(of: b, &flow)
                continue
            }
            flow.y += max(0, (first ? 0 : gap(before: b.k)) + extra)
            first = false
            block(b, sid: sid, parent: parent, &flow)
            flushInserts(of: b, &flow)
        }
    }

    /// ブロックの後に、それ（と、縦に積まない要素）への差し込みを置く。
    private mutating func flushInserts(of b: Block, _ flow: inout Flow) {
        var ids: [String] = []
        switch b.content {
        case .figtable(let c, let r): ids = c.map(\.meta.bid) + r.map(\.meta.bid)
        case .strip(let f, _, _): ids = f.map(\.meta.bid)
        case .pair(let l, let r, _): ids = [l.meta.bid, r.meta.bid]
        case .linked(let x, let y, _, _): ids = [x.meta.bid, y.meta.bid]
        default: break
        }
        for id in ids + [b.bid] { putAfter(id, &flow) }
    }
    private mutating func putAfter(_ bid: String, _ flow: inout Flow) {
        if let list = pending.removeValue(forKey: bid) { put(list, after: bid, &flow) }
    }

    private mutating func put(_ list: [Insert], after: String?, _ flow: inout Flow) {
        for i in list {
            flow.clear()
            if flow.y > 0 { flow.y += styles.gap.block }
            let r: Rect
            if i.kind == .space { r = Rect(flow.x, flow.y, flow.width, snap(max(0, i.h ?? 0))) }
            else { r = objectRect(i.ref ?? "", "差し込み \(i.iid)", nil, x: flow.x, y: flow.y, width: flow.width, fallback: i.h) }
            placed.append(InsertFrame(iid: i.iid, kind: i.kind, ref: i.ref, after: after, frame: r))
            flow.y = r.maxY
        }
    }

    // MARK: 部品

    private mutating func open(_ bid: String, _ kind: String, _ parent: String?, _ sid: String) -> Int {
        frames.append(BlockFrame(bid: bid, kind: kind, parent: parent, sid: sid, frame: Rect(0, 0, 0, 0), figure: nil, figureRef: nil, text: "", lines: [], marks: []))
        return frames.count - 1
    }

    private func smd(_ s: String) -> SMDText { SMDText(s) }

    /// 文を流し込み、ブロックの表示の文字列に足す。欄が 2 つ目からは改行でつなぐ。
    @discardableResult
    private mutating func text(_ n: Int, _ t: SMDText, _ font: Styles.Font, _ flow: inout Flow, hang: Double = 0, align: LineBreaker.Align = .left, box: Bool = true) -> Rect? {
        let d = t.display
        if d.isEmpty && t.runs.isEmpty { return nil }
        if !frames[n].text.isEmpty { frames[n].text += "\n" }
        let base = frames[n].text.unicodeScalars.count
        frames[n].text += d.string
        let (lines, marks) = breaker.place(t, font: font, base: base, flow: &flow, hang: hang, align: align)
        frames[n].lines += lines
        let who = owner(n)
        shapes += marks.map { var s = $0; s.bid = who; return s }
        return lines.map(\.frame).reduce(nil) { $0?.union($1) ?? $1 }
    }

    /// 決まった枠の中に文を置き、使った高さを返す。
    @discardableResult
    private mutating func cell(_ n: Int, _ s: String, _ font: Styles.Font, x: Double, y: Double, width: Double, align: LineBreaker.Align = .left, hang: Double = 0) -> Double {
        var f = Flow(x: x, width: max(1, width), y: y)
        text(n, smd(s), font, &f, hang: hang, align: align)
        return f.y - y
    }

    private func width(_ s: String, _ font: Styles.Font) -> Double {
        breaker.atoms(SMDText(s), font, base: 0, columnWidth: .greatestFiniteMagnitude).reduce(0) { $0 + $1.total }
    }

    /// 番号や記号（本文の範囲に入らない文字）。
    private mutating func mark(_ n: Int, _ kind: GlyphRun.Kind, _ s: String, _ font: Styles.Font, x: Double, baseline: Double) {
        frames[n].marks.append(GlyphRun(kind: kind, text: s, note: nil, start: 0, end: 0, x: x, y: baseline, width: width(s, font), size: font.size,
                                        bold: font.bold, underline: false, voice: false, offsets: [], starts: []))
    }

    private func firstBaseline(_ font: Styles.Font, _ y: Double) -> Double {
        let h = snap(font.size * font.leading), a = resources.metrics.ascent(font), d = resources.metrics.descent(font)
        return snap(y + (h - a - d) / 2 + a)
    }
    private func lineHeight(_ font: Styles.Font) -> Double { snap(font.size * font.leading) }

    private mutating func frameShape(_ kind: Shape.Kind, _ n: Int, _ r: Rect, _ line: Double) {
        shapes.append(Shape(kind: kind, bid: owner(n), rect: r, points: [], line: line))
    }
    /// 節の見出しは bid を持たない。
    private func owner(_ n: Int) -> String? { frames[n].bid.isEmpty ? nil : frames[n].bid }
    private mutating func lineShape(_ kind: Shape.Kind, _ n: Int, _ p: [Point], _ line: Double = 0.8) {
        let r = p.dropFirst().reduce(Rect(p[0].x, p[0].y, 0, 0)) { $0.union(Rect($1.x, $1.y, 0, 0)) }
        shapes.append(Shape(kind: kind, bid: owner(n), rect: r, points: p, line: line))
    }

    /// 図を幅 w に合わせて置く。高すぎるときは縮めて中央に寄せる。
    private mutating func figure(_ n: Int, _ ref: String, x: Double, y: Double, width w: Double, center: Bool = true) -> Rect {
        var aspect = styles.figure.fallbackAspect
        if let s = resources.sizes[ref], s.w > 0, s.h > 0 { aspect = s.h / s.w }
        else { issues.append(Issue(.warning, "figure.size", bid: frames[n].bid, "図 \(ref) の大きさが分からないので、仮の比率で置いた")) }
        var fw = w, fh = snap(w * aspect)
        if fh > styles.figure.maxHeight { fh = snap(styles.figure.maxHeight); fw = snap(fh / aspect) }
        let r = Rect(center ? x + snap((w - fw) / 2) : x, y, fw, fh)
        frames[n].figure = r; frames[n].figureRef = ref
        return r
    }

    /// 複合ブロックの 1 枠（幅 w）の中央に、上限を超えない幅で図を置く。
    private mutating func inner(_ n: Int, _ ref: String, x: Double, y: Double, width w: Double, column: Double) -> Rect {
        let fw = min(w, snap(column * styles.composite.maxFigure))
        return figure(n, ref, x: x + snap((w - fw) / 2), y: y, width: fw)
    }

    private mutating func objectRect(_ ref: String, _ what: String, _ bid: String?, x: Double, y: Double, width: Double, fallback: Double? = nil) -> Rect {
        guard let s = resources.sizes[ref], s.w > 0, s.h > 0 else {
            issues.append(Issue(.warning, "object.size", bid: bid, "\(what) のオブジェクト「\(ref)」の大きさが分からないので、仮の高さで置いた"))
            return Rect(x, y, width, snap(fallback ?? styles.keepFallback))
        }
        return s.w <= width ? Rect(x, y, snap(s.w), snap(s.h)) : Rect(x, y, width, snap(s.h * width / s.w))
    }

    // MARK: 見出し

    /// 番号の見せ方。`⓪` や `(1)` のように記号ごと書かれていれば、そのまま使う。
    private func numText(_ num: String, _ style: NumStyle?) -> String {
        switch style {
        case .paren: return num.hasPrefix("(") || num.hasPrefix("（") ? num : "(\(num))"
        case .circled:
            if let v = Int(num), (0...20).contains(v) { return v == 0 ? "⓪" : Scalars([Unicode.Scalar(UInt32(0x2460 + v - 1))!]).string }
        case .black:
            if let v = Int(num), (1...10).contains(v) { return Scalars([Unicode.Scalar(UInt32(0x2776 + v - 1))!]).string }
        default: break
        }
        return num
    }

    private mutating func heading(_ n: Int, _ h: Head, _ flow: inout Flow) {
        let font: Styles.Font, indent: Double
        switch h.style {
        case .boxed: font = styles.text.boxed; indent = 0
        case .circled, nil: font = styles.text.circled; indent = 0
        case .paren: font = styles.text.paren; indent = styles.indent.paren
        case .black: font = styles.text.black; indent = styles.indent.black
        }
        let top = flow.y
        var hang = indent, badge: Rect?
        if let num = h.num {
            let s = numText(num, h.style), w = width(s, font), f = styles.frame.num
            let pad = h.style == .boxed ? f.padX + f.line : 0
            // 番号と文の 1 行目をそろえるため、文を置いてから番号を置く
            hang += w + 2 * pad + styles.indent.symbolGap
            let r = text(n, smd(h.text), font, &flow, hang: hang)
            let y0 = frames[n].lines.first?.frame.y ?? flow.y
            let x0 = (frames[n].lines.first?.frame.x ?? flow.x + hang) - hang + indent
            if r == nil { flow.y += lineHeight(font) }
            let base = frames[n].lines.first?.baseline ?? firstBaseline(font, y0)
            mark(n, .num, s, font, x: x0 + pad, baseline: base)
            let a = resources.metrics.ascent(font), d = resources.metrics.descent(font)
            let b = Rect(x0, base - a - f.padY, w + 2 * pad, a + d + 2 * f.padY)
            if h.style == .boxed { frameShape(.badge, n, b, f.line) }
            badge = Rect(x0, y0, w + 2 * pad, lineHeight(font))
        } else {
            text(n, smd(h.text), font, &flow, hang: hang)
        }
        let rects = frames[n].lines.map(\.frame) + (badge.map { [$0] } ?? [])
        frames[n].frame = rects.dropFirst().reduce(rects.first ?? Rect(flow.x, top, flow.width, 0)) { $0.union($1) }
    }

    /// 記号や番号を頭に付け、文を字下げしてそろえる。
    private mutating func hanging(_ n: Int, _ kind: GlyphRun.Kind, _ sym: String, _ symFont: Styles.Font, _ body: SMDText, _ flow: inout Flow, minHang: Double = 0) {
        let font = styles.text.body
        let hang = max(minHang, width(sym, symFont) + styles.indent.symbolGap)
        let top = flow.y
        let r = text(n, body, font, &flow, hang: hang)
        if r == nil { flow.y += lineHeight(font) }
        let first = frames[n].lines.first
        let x = (first?.frame.x ?? flow.x + hang) - hang
        mark(n, kind, sym, symFont, x: x, baseline: first?.baseline ?? firstBaseline(font, top))
        let m = Rect(x, first?.frame.y ?? top, hang, lineHeight(font))
        frames[n].frame = r?.union(m) ?? m
    }

    // MARK: ブロック

    /// 微調整を当てた図。
    private func adjusted(_ b: Block) -> Block {
        guard case .fig(var f) = b.content, let o = overrides[b.bid] else { return b }
        f.size = o.size ?? f.size; f.side = o.side ?? f.side; f.wrap = o.wrap ?? f.wrap
        return Block(b.meta, .fig(f))
    }

    private mutating func block(_ b: Block, sid: String, parent: String?, _ flow: inout Flow) {
        let b = adjusted(b)
        // 文は図の横に流せる。それ以外は図の下から始める。
        switch b.content {
        case .p, .lead, .h, .list, .steps, .link, .formula: break
        default: flow.clear()
        }
        let n = open(b.bid, b.k, parent, sid)
        let x = flow.x, w = flow.width, top = flow.y
        let body = styles.text.body, cap = styles.text.caption, c = styles.composite
        let o = overrides[b.bid]

        switch b.content {
        case .title(let t):
            let f = styles.frame.title, font = styles.text.title, pad = f.padX + f.line
            let tw = min(w, width(t, font) + 2 * pad)
            let bx = x + snap((w - tw) / 2)
            let h = cell(n, t, font, x: bx + pad, y: top + f.padY, width: tw - 2 * pad, align: .center)
            frames[n].frame = Rect(bx, top, tw, h + 2 * f.padY)
            frameShape(.frame, n, frames[n].frame, f.line)
            flow.y = frames[n].frame.maxY

        case .h(let h): heading(n, h, &flow)

        case .p(let s), .link(_, let s):
            let r = text(n, smd(s), body, &flow)
            frames[n].frame = r ?? Rect(x, top, w, 0)

        case .lead(let sym, let s): hanging(n, .sym, sym, body, smd(s), &flow)

        case .formula(let tex, let boxed, let label): formula(n, tex, boxed, label, &flow)

        case .fig(let f): fig(n, f, &flow, at: flow.y, floating: false)

        case .figtable(let cols, let rows): figtable(n, b.bid, sid, cols, rows, &flow)

        case .cases(let items):
            for (i, it) in items.enumerated() {
                if i > 0 { flow.y += styles.gap.item }
                let m = open(it.meta.bid, "cases.items", b.bid, sid), y0 = flow.y
                let hang = width(it.label, styles.text.label) + styles.indent.symbolGap
                let below = c.caseFigure >= 1
                let fw = it.fig == nil || below ? 0 : snap(w * c.caseFigure)
                let tw = w - (fw > 0 ? fw + styles.figure.gutter : 0)
                mark(m, .label, it.label, styles.text.label, x: x, baseline: firstBaseline(body, y0))
                var y = y0
                var strong = body; strong.bold = true
                y += cell(m, it.cond, strong, x: x, y: y, width: tw, hang: hang)
                y += cell(m, it.smd, body, x: x, y: y, width: tw, hang: hang)
                if let r = it.result { y += styles.gap.lead; y += cell(m, r, body, x: x, y: y, width: tw, hang: hang) }
                y = max(y, y0 + lineHeight(body))
                if let ref = it.fig {
                    if below { y += styles.gap.lead; y = figure(m, ref, x: x, y: y, width: w).maxY }
                    else { y = max(y, figure(m, ref, x: x + w - fw, y: y0, width: fw).maxY) }
                }
                frames[m].frame = Rect(x, y0, w, y - y0)
                flow.y = y
                putAfter(it.meta.bid, &flow)
            }
            frames[n].frame = Rect(x, top, w, flow.y - top)

        case .strip(let fs, let arrow, let after):
            let per = max(1, min(fs.count, Int(((w + c.gutter) / (c.minFrame + c.gutter)).rounded(.down))))
            let fw = snapDown((w - c.gutter * Double(per - 1)) / Double(per))
            var y = top
            for row in stride(from: 0, to: fs.count, by: per) {
                if row > 0 { y += styles.gap.figure }
                var bottom = y, figs: [Rect] = []
                // ラベルのあるコマと無いコマで、図の上端をそろえる
                let labels = fs[row..<min(row + per, fs.count)].contains { $0.label != nil } ? lineHeight(styles.text.label) : 0
                for (j, f) in fs[row..<min(row + per, fs.count)].enumerated() {
                    let m = open(f.meta.bid, "strip.frames", b.bid, sid)
                    let fx = x + (fw + c.gutter) * Double(j)
                    if let l = f.label { mark(m, .label, l, styles.text.label, x: fx, baseline: firstBaseline(styles.text.label, y)) }
                    let r = inner(m, f.fig, x: fx, y: y + labels, width: fw, column: w)
                    figs.append(r)
                    var fy = r.maxY
                    if !f.caption.isEmpty { fy += styles.figure.captionGap; fy += cell(m, f.caption, cap, x: fx, y: fy, width: fw, align: .center) }
                    frames[m].frame = Rect(fx, y, fw, fy - y)
                    bottom = max(bottom, fy)
                }
                for (l, r) in zip(figs, figs.dropFirst()) {
                    let ay = snap((max(l.y, r.y) + min(l.maxY, r.maxY)) / 2)
                    lineShape(.arrow, n, [Point(l.maxX + 2, ay), Point(r.x - 2, ay)])
                }
                y = bottom
            }
            if let a = arrow {
                y += styles.gap.lead
                lineShape(.arrow, n, [Point(x, y + snap(c.arrowHeight / 2)), Point(x + w, y + snap(c.arrowHeight / 2))], c.arrowHeight / 2)
                y += c.arrowHeight
                y += cell(n, a, styles.text.label, x: x, y: y, width: w, align: .center)
            }
            flow.y = y
            if !after.isEmpty { blocks(after, sid: sid, parent: b.bid, &flow, first: false); flow.clear() }
            frames[n].frame = Rect(x, top, w, flow.y - top)

        case .pair(let l, let r, let bracket):
            let fw = snapDown((w - c.gutter) / 2)
            // 見出しの高さをそろえ、2 つの図の上端を合わせる
            var tops = top, ids: [Int] = []
            for (side, kind, sx) in [(l, "pair.left", x), (r, "pair.right", x + w - fw)] {
                let m = open(side.meta.bid, kind, b.bid, sid); ids.append(m)
                if let h = side.head { tops = max(tops, top + cell(m, h, styles.text.label, x: sx, y: top, width: fw, align: .center)) }
            }
            var bottom = tops
            for (m, side, sx) in [(ids[0], l, x), (ids[1], r, x + w - fw)] {
                let f = inner(m, side.fig, x: sx, y: tops, width: fw, column: w)
                var y = f.maxY
                if !side.caption.isEmpty { y += styles.figure.captionGap; y += cell(m, side.caption, cap, x: sx, y: y, width: fw, align: .center) }
                frames[m].frame = Rect(sx, top, fw, y - top)
                bottom = max(bottom, y)
            }
            if !bracket.isEmpty {
                let y = bottom + styles.gap.lead
                lineShape(.bracket, n, [Point(x, y), Point(x, y + c.bracketHeight), Point(x + w, y + c.bracketHeight), Point(x + w, y)])
                bottom = y + c.bracketHeight + styles.gap.lead
                bottom += cell(n, bracket, body, x: x, y: bottom, width: w, align: .center)
            }
            frames[n].frame = Rect(x, top, w, bottom - top)
            flow.y = bottom

        case .linked(let p, let q, let kind, let label):
            let cw = snapDown((w - min(c.linkLength, w / 4)) / 2), fw = min(cw, snap(w * c.maxFigure)), pad = cw - fw
            let m1 = open(p.meta.bid, "linked.a", b.bid, sid), r1 = figure(m1, p.fig, x: x + pad, y: top, width: fw)
            let m2 = open(q.meta.bid, "linked.b", b.bid, sid), r2 = figure(m2, q.fig, x: x + w - cw, y: top, width: fw)
            frames[m1].frame = r1; frames[m2].frame = r2
            let y = snap((min(r1.maxY, r2.maxY) + top) / 2)
            lineShape(kind == .arrow ? .arrow : .dashed, n, [Point(r1.maxX, y), Point(r2.x, y)], kind == .arrow ? 3 : 0.8)
            var bottom = max(r1.maxY, r2.maxY)
            if !label.isEmpty { bottom += styles.figure.captionGap; bottom += cell(n, label, cap, x: x, y: bottom, width: w, align: .center) }
            frames[n].frame = Rect(x, top, w, bottom - top)
            flow.y = bottom

        case .callout(let label, let s, let to):
            let f = styles.frame.callout, pad = f.padX + f.line
            var inner = Flow(x: x + pad, width: w - 2 * pad, y: top + f.padY)
            if let l = label { hanging(n, .label, l, styles.text.label, smd(s), &inner) }
            else { text(n, smd(s), body, &inner) }
            let r = Rect(x, top, w, inner.y + f.padY - top)
            frames[n].frame = r
            frameShape(.frame, n, r, f.line)
            if let to { leaders.append((n, r, to)) }
            flow.y = r.maxY

        case .ref(let label, let list):
            cell(n, label, styles.text.label, x: x, y: top, width: w)
            var inner = Flow(x: x + styles.indent.nested, width: w - styles.indent.nested, y: frames[n].lines.last?.frame.maxY ?? top)
            let y0 = inner.y
            blocks(list, sid: sid, parent: b.bid, &inner, first: false)
            inner.clear()
            if inner.y > y0 { lineShape(.rule, n, [Point(x + snap(styles.indent.nested / 3), y0), Point(x + snap(styles.indent.nested / 3), inner.y)], 0.5) }
            flow.y = inner.y
            frames[n].frame = Rect(x, top, w, flow.y - top)

        case .steps(let items):
            let hang = (items.map { width($0.label, styles.text.label) }.max() ?? 0) + styles.indent.symbolGap
            stacked(n, items.map { ($0.meta.bid, $0.label, $0.smd) }, "steps.items", hang, &flow)

        case .list(let items):
            let labels = items.indices.map { styles.listMarker == "bullet" ? "・" : "(\($0 + 1))" }
            let hang = (labels.map { width($0, body) }.max() ?? 0) + styles.indent.symbolGap
            stacked(n, zip(items, labels).map { ($0.meta.bid, $1, $0.smd) }, "list.items", hang, &flow)

        case .example(let problem, let marks, let solutions):
            let f = styles.frame.problem, pad = f.padX + f.line
            var t = smd(problem)
            for m in t.box(marks) { issues.append(Issue(.warning, "example.key_mark", bid: b.bid, "囲む語「\(m)」が問題文に無い")) }
            var inner = Flow(x: x + pad, width: w - 2 * pad, y: top + f.padY)
            text(n, t, body, &inner)
            let r = Rect(x, top, w, inner.y + f.padY - top)
            frameShape(.frame, n, r, f.line)
            flow.y = r.maxY
            for s in solutions {
                flow.y += styles.gap.heading
                let m = open(s.meta.bid, "example.solutions", b.bid, sid), y0 = flow.y
                flow.y += cell(m, s.label, styles.text.label, x: x, y: y0, width: w)
                var col = Flow(x: x + styles.indent.nested, width: w - styles.indent.nested, y: flow.y)
                blocks(s.blocks, sid: sid, parent: s.meta.bid, &col, first: false)
                col.clear()
                flow.y = col.y
                frames[m].frame = Rect(x, y0, w, flow.y - y0)
                putAfter(s.meta.bid, &flow)
            }
            frames[n].frame = Rect(x, top, w, flow.y - top)

        case .space(let h):
            frames[n].frame = Rect(x, top, w, snap(max(0, o?.h ?? h)))
            flow.y = frames[n].frame.maxY

        case .keep(let ref):
            let r = objectRect(ref, "keep", b.bid, x: x, y: top, width: w)
            frames[n].frame = r; frames[n].figureRef = ref
            flow.y = r.maxY

        case .figslot(let sw, let sh, let hint):
            let r = Rect(x, top, min(w, snap(sw)), snap(max(0, o?.h ?? sh)))
            frames[n].frame = r; frames[n].figure = r
            cell(n, hint, cap, x: r.x + c.cellPad, y: r.y + c.cellPad, width: r.w - 2 * c.cellPad)
            frameShape(.slot, n, r, 0.8)
            flow.y = r.maxY
        }
    }

    private mutating func stacked(_ n: Int, _ items: [(bid: String, label: String, smd: String)], _ kind: String, _ hang: Double, _ flow: inout Flow) {
        let top = flow.y
        var all: Rect?
        for (i, it) in items.enumerated() {
            if i > 0 { flow.y += styles.gap.lead }
            let m = open(it.bid, kind, frames[n].bid, frames[n].sid)
            hanging(m, .label, it.label, kind == "steps.items" ? styles.text.label : styles.text.body, smd(it.smd), &flow, minHang: hang)
            all = all?.union(frames[m].frame) ?? frames[m].frame
            putAfter(it.bid, &flow)
        }
        frames[n].frame = all ?? Rect(flow.x, top, flow.width, 0)
    }

    private mutating func formula(_ n: Int, _ tex: String, _ boxed: Bool, _ label: String?, _ flow: inout Flow) {
        let body = styles.text.body, f = styles.frame.formula
        var m = resources.metrics.math(tex, font: body)
        let pad = boxed ? f.padX + f.line : 0, padY = boxed ? f.padY : 0
        let lw = label.map { width($0, body) + styles.indent.symbolGap } ?? 0
        let need = max(styles.indent.formula, lw) + m.width + 2 * pad
        var slot = flow.slot(flow.y, m.ascent + m.descent + 2 * padY)
        while slot.w < need, let y = flow.nextEdge(below: flow.y) { flow.y = y; slot = flow.slot(y, m.ascent + m.descent + 2 * padY) }
        var indent = max(styles.indent.formula, lw)
        if need > slot.w { indent = lw }
        var size = body.size
        let room = max(1, slot.w - indent - 2 * pad)
        if m.width > room {   // 段より長い式は、入る大きさまで縮める
            let k = room / m.width
            m = MathSize(width: room, ascent: snap(m.ascent * k), descent: snap(m.descent * k)); size = snap(size * k)
            issues.append(Issue(.warning, "formula.width", bid: frames[n].bid, "式が段の幅に入らないので縮めた"))
        }
        let r = Rect(slot.x + indent, flow.y, m.width + 2 * pad, m.ascent + m.descent + 2 * padY)
        let base = r.y + padY + m.ascent, len = tex.unicodeScalars.count
        let run = GlyphRun(kind: .math, text: tex, note: nil, start: 0, end: len, x: r.x + pad, y: base, width: m.width, size: size,
                           bold: false, underline: false, voice: false, offsets: [], starts: [])
        frames[n].text = tex
        frames[n].lines = [TextLine(frame: r.inset(pad, padY), baseline: base, start: 0, end: len, runs: [run])]
        if let label { mark(n, .label, label, body, x: slot.x, baseline: base) }
        frames[n].frame = label == nil ? r : Rect(slot.x, r.y, r.maxX - slot.x, r.h)
        if boxed { frameShape(.frame, n, r, f.line) }
        flow.y = r.maxY
    }

    private func figWidth(_ f: Fig, _ flow: Flow) -> Double {
        let ratio: Double = switch f.size { case .S: styles.figure.s; case .M: styles.figure.m; case .L: styles.figure.l; case .full: styles.figure.full }
        return min(flow.width, snap(flow.width * ratio))
    }
    /// 横に文を流せるか。残りの幅が狭すぎれば回り込ませない。
    private func wraps(_ f: Fig, _ flow: Flow) -> Bool {
        f.wrap && f.side != .center && flow.width - figWidth(f, flow) - styles.figure.gutter >= styles.figure.minWrapChars * styles.text.body.size
    }

    private mutating func fig(_ n: Int, _ f: Fig, _ flow: inout Flow, at y: Double, floating: Bool) {
        let fw = figWidth(f, flow), left = f.side == .left
        let bx: Double = switch f.side { case .left: flow.x; case .right: flow.x + flow.width - fw; case .center: flow.x + snap((flow.width - fw) / 2) }
        var bottom = figure(n, f.ref, x: bx, y: y, width: fw).maxY
        let below = ([f.caption] + (f.labels.isEmpty ? [] : [f.labels.joined(separator: "／")])).filter { !$0.isEmpty }
        for t in below { bottom += styles.figure.captionGap; bottom += cell(n, t, styles.text.caption, x: bx, y: bottom, width: fw) }
        frames[n].frame = Rect(bx, y, fw, bottom - y)
        if floating {
            let g = styles.figure.gutter
            flow.floats.append((left, Rect(left ? bx : bx - g, y, fw + g, bottom - y + styles.gap.block)))
        } else { flow.y = bottom }
    }

    private mutating func figtable(_ n: Int, _ bid: String, _ sid: String, _ cols: [FigCol], _ rows: [TableRow], _ flow: inout Flow) {
        let c = styles.composite, body = styles.text.body, x = flow.x, w = flow.width, top = flow.y
        let hw = snap(w * c.rowHead), k = max(1, Double(cols.count))
        let cw = snapDown(max(1, (w - hw - c.gutter * (k - 1)) / k))
        func colX(_ i: Int) -> Double { x + hw + (cw + c.gutter) * Double(i) }

        let ids = cols.map { open($0.meta.bid, "figtable.cols", bid, sid) }
        var y = top + c.cellPad, headH = 0.0
        for (i, col) in cols.enumerated() { headH = max(headH, cell(ids[i], col.head, styles.text.label, x: colX(i), y: y, width: cw, align: .center)) }
        y += headH
        var bottom = y
        for (i, col) in cols.enumerated() where col.fig != nil { bottom = max(bottom, inner(ids[i], col.fig!, x: colX(i), y: y, width: cw, column: w).maxY) }
        for (i, m) in ids.enumerated() { frames[m].frame = Rect(colX(i), top, cw, bottom + c.cellPad - top) }
        y = bottom + c.cellPad
        var rules = [y]
        for r in rows {
            let m = open(r.meta.bid, "figtable.rows", bid, sid), y0 = y
            var h = cell(m, r.head, body, x: x, y: y0 + c.cellPad, width: hw - c.cellPad)
            for (i, s) in r.cells.enumerated() where i < cols.count { h = max(h, cell(m, s, body, x: colX(i), y: y0 + c.cellPad, width: cw, align: .center)) }
            h = max(h, lineHeight(body))
            for (i, s) in r.rel.enumerated() where !s.isEmpty && i + 1 < cols.count {
                mark(m, .rel, s, body, x: colX(i) + cw + snap((c.gutter - width(s, body)) / 2), baseline: firstBaseline(body, y0 + c.cellPad))
            }
            y = y0 + h + 2 * c.cellPad
            frames[m].frame = Rect(x, y0, w, y - y0)
            rules.append(y)
        }
        frames[n].frame = Rect(x, top, w, y - top)
        frameShape(.frame, n, frames[n].frame, 0.6)
        for r in rules.dropLast() { lineShape(.rule, n, [Point(x, r), Point(x + w, r)], 0.4) }
        lineShape(.rule, n, [Point(x + hw - snap(c.cellPad / 2), top), Point(x + hw - snap(c.cellPad / 2), y)], 0.4)
        flow.y = y
    }

    /// 注記の枠から、指す先の図（無ければブロックの枠）へ、いちばん近い所を結ぶ。
    private mutating func connectLeaders() {
        for l in leaders {
            guard let t = frames.first(where: { $0.bid == l.to }), t.bid != frames[l.from].bid else {
                issues.append(Issue(.warning, "callout.leader_to", bid: frames[l.from].bid, "引出線の先 \(l.to) が無い")); continue
            }
            let a = l.box, b = t.figure ?? t.frame
            func near(_ lo: Double, _ hi: Double, _ lo2: Double, _ hi2: Double) -> (Double, Double) {
                if hi < lo2 { return (hi, lo2) }
                if hi2 < lo { return (lo, hi2) }
                let m = snap((max(lo, lo2) + min(hi, hi2)) / 2); return (m, m)
            }
            let (ax, bx) = near(a.x, a.maxX, b.x, b.maxX), (ay, by) = near(a.y, a.maxY, b.y, b.maxY)
            lineShape(.leader, l.from, [Point(ax, ay), Point(bx, by)], 0.6)
        }
    }
}

/// 点にあるブロックと、文字の上ならその範囲（`RKTypeset.hitTest`）。要素があれば要素を返す。
public func hitTest(_ layout: RegionLayout, _ p: Point) -> (bid: String, textRange: Range<Int>?)? {
    // 子は親より後にあるので、最後に当たったものがいちばん内側
    guard let b = layout.blocks.last(where: { $0.frame.contains(p) }) else { return nil }
    for l in b.lines where l.frame.contains(p) {
        for r in l.runs where p.x >= r.x && p.x < r.x + r.width && r.end > r.start {
            guard let n = r.offsets.lastIndex(where: { r.x + $0 <= p.x }) ?? (r.starts.isEmpty ? nil : 0) else { return (b.bid, r.start..<r.end) }
            return (b.bid, r.starts[n]..<(n + 1 < r.starts.count ? r.starts[n + 1] : r.end))
        }
    }
    return (b.bid, nil)
}
