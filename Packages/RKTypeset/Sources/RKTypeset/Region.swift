import Foundation

// リージョンの組み立て（DESIGN.md §4.11）: 見出し帯 → 印刷の流れ → 拾い帯 → 余白置き場 → 自由領域。

public struct PickItem: Equatable, Sendable {
    /// `card` は問答や結論のカード（対象の拾いの直後に置く）。
    public enum Kind: String, Codable, Sendable { case term, passage, figure, card }
    public var oid: String, kind: Kind, text: String
    /// 図（元の大きさ）とカード（描いた大きさ）。
    public var size: Size?
    public init(_ oid: String, _ kind: Kind, text: String = "", size: Size? = nil) { self.oid = oid; self.kind = kind; self.text = text; self.size = size }
}

public struct RegionInput: Sendable {
    public var rid: String
    public var head: Head?
    /// 周回のバッジの数と、音声解説のチップの有無。
    public var laps: Int, hasAudio: Bool
    /// 現在の版のレイアウト。1 周目（版が無い）なら nil。
    public var print: RegionLayout?
    public var picks: [PickItem]
    /// 余白置き場と自由領域の中身の大きさ（帯の左上から）。
    public var marginExtent: Double, freeExtent: Double
    public init(rid: String, head: Head? = nil, laps: Int = 0, hasAudio: Bool = false, print: RegionLayout? = nil, picks: [PickItem] = [],
                marginExtent: Double = 0, freeExtent: Double = 0) {
        self.rid = rid; self.head = head; self.laps = laps; self.hasAudio = hasAudio; self.print = print
        self.picks = picks; self.marginExtent = marginExtent; self.freeExtent = freeExtent
    }
}

public struct PickFrame: Codable, Equatable, Sendable {
    public var oid: String, frame: Rect, lines: [TextLine]
    /// 周回の印（①②③）の場所。カードには付けない。
    public var badge: Rect?
}

public struct RegionFrame: Codable, Equatable, Sendable {
    public var rid: String, width: Double, height: Double
    /// 帯の枠。空の帯も高さ 0 で持つので、`region` アンカーはいつでも解ける。
    public var head: Rect, print: Rect, picks: Rect, margin: Rect, free: Rect
    public var headLines: [TextLine], headMarks: [GlyphRun]
    /// 周回のバッジと音声解説のチップ（左から）。
    public var badges: [Rect]
    public var pickFrames: [PickFrame]

    /// `region` アンカーの基準（§4.8）。
    public func origin(of band: Band?) -> Point {
        switch band {
        case .head: Point(head.x, head.y)
        case .picks: Point(picks.x, picks.y)
        case .margin: Point(margin.x, margin.y)
        case .free: Point(free.x, free.y)
        case nil: Point(0, 0)
        }
    }
}

public func assembleRegion(_ input: RegionInput, styles: Styles = .provisional, width: Double? = nil, metrics: any TextMetrics = FixedMetrics()) -> RegionFrame {
    let styles = styles.onGrid()
    let width = snap(width ?? styles.page.width), g = styles.region
    let x = styles.page.marginLeft, w = max(1, width - styles.page.marginLeft - styles.page.marginRight)
    let breaker = LineBreaker(styles: styles, metrics: metrics)
    var y = 0.0

    // 1. 見出し帯。文は `layout` の見出しと同じ組み方をする。右端にバッジを並べる。
    var headLines: [TextLine] = [], headMarks: [GlyphRun] = [], badges: [Rect] = []
    let count = input.laps + (input.hasAudio ? 1 : 0)
    let badgeWidth = Double(count) * (g.badge + 4)
    if let h = input.head {
        let doc = PrintDoc(eid: "", rid: input.rid, chapterID: nil, sections: [Section(sid: "head", head: h, blocks: [])])
        let l = layout(doc, styles: styles, width: width - badgeWidth, resources: LayoutResources(metrics: metrics))
        headLines = l.sections[0].head?.lines ?? []; headMarks = l.sections[0].head?.marks ?? []
        y = l.height
    }
    for n in 0..<count { badges.append(Rect(x + w - badgeWidth + 4 + Double(n) * (g.badge + 4), 2, g.badge, g.badge)) }
    if count > 0 { y = max(y, g.badge + 4) }
    let head = Rect(0, 0, width, y)
    func next(_ h: Double) -> Rect {
        if h > 0 && y > 0 { y += g.bandGap }
        let r = Rect(0, y, width, h); y += h; return r
    }

    // 2. 印刷の流れ
    let print = next(input.print?.height ?? 0)

    // 3. 拾い帯: 用語はチップ、文は 3 行までのカード、図は S の大きさ。入るだけ横に並べ、カードは 1 段を使う。
    var frames: [PickFrame] = [], px = x, py = 0.0, rowHeight = 0.0
    let small = styles.text.caption, body = styles.text.body
    func wrap() { if px > x { py += rowHeight + g.itemGap; px = x; rowHeight = 0 } }
    for p in input.picks {
        var lines: [TextLine] = [], size: Size
        let tag = p.kind == .card ? 0 : g.badge + 2
        func text(_ font: Styles.Font, _ box: Double, _ maxLines: Int) -> Double {
            var f = Flow(x: g.chipPadX + tag, width: max(1, box - 2 * g.chipPadX - tag), y: g.chipPadY)
            lines = breaker.place(SMDText(p.text), font: font, base: 0, flow: &f, maxLines: maxLines).lines
            return f.y + g.chipPadY
        }
        switch p.kind {
        case .term:
            let tw = breaker.atoms(SMDText(p.text), body, base: 0, columnWidth: w).reduce(0) { $0 + $1.total }
            let cw = min(w, tw + 2 * g.chipPadX + tag)
            size = Size(cw, text(body, cw, .max))
        case .passage: size = Size(w, text(body, w, g.passageLines))
        case .figure:
            let fw = snap(w * styles.figure.s), s = p.size
            let fh = snap(fw * (s.map { $0.w > 0 ? $0.h / $0.w : nil } ?? styles.figure.fallbackAspect)!)
            size = Size(fw, fh)
            if !p.text.isEmpty {
                var f = Flow(x: 0, width: fw, y: fh + styles.figure.captionGap)
                lines = breaker.place(SMDText(p.text), font: small, base: 0, flow: &f).lines
                size.h = f.y
            }
        case .card:
            let s = p.size ?? Size(w, styles.keepFallback)
            size = s.w <= w ? Size(snap(s.w), snap(s.h)) : Size(w, snap(s.h * w / s.w))
        }
        if p.kind == .card || p.kind == .passage || px + size.w > x + w { wrap() }
        let at = Rect(px, py, size.w, size.h)
        frames.append(PickFrame(oid: p.oid, frame: at, lines: lines, badge: tag > 0 ? Rect(px + 2, py + 2, g.badge, g.badge) : nil))
        rowHeight = max(rowHeight, size.h); px += size.w + g.itemGap
        if p.kind == .card || p.kind == .passage { wrap() }
    }
    let picks = next(frames.map(\.frame.maxY).max() ?? 0)
    for n in frames.indices {
        let f = frames[n].frame
        frames[n].frame = f.offset(0, picks.y)
        frames[n].badge = frames[n].badge?.offset(0, picks.y)
        frames[n].lines = frames[n].lines.map { $0.moved(f.x, f.y + picks.y) }
    }

    // 4. 余白置き場（あるときだけ） 5. 自由領域
    let margin = next(snap(max(0, input.marginExtent)))
    let free = next(max(g.freeMin, snap(input.freeExtent)))
    return RegionFrame(rid: input.rid, width: width, height: y, head: head, print: print, picks: picks, margin: margin, free: free,
                       headLines: headLines, headMarks: headMarks, badges: badges, pickFrames: frames)
}

extension TextLine {
    func moved(_ dx: Double, _ dy: Double) -> TextLine {
        var l = self
        l.frame = frame.offset(dx, dy); l.baseline += dy
        for n in l.runs.indices { l.runs[n].x += dx; l.runs[n].y += dy }
        return l
    }
}

public struct SheetFrame: Codable, Equatable, Sendable {
    public struct Item: Codable, Equatable, Sendable { public var rid: String, y: Double, height: Double }
    public var regions: [Item]
    public var height: Double
}

/// シートの上でのリージョンの位置: 前のリージョンの高さの合計に、間隔（24pt）を足したもの。
public func stackRegions(_ regions: [RegionFrame], styles: Styles = .provisional) -> SheetFrame {
    var y = 0.0, out: [SheetFrame.Item] = []
    for r in regions {
        if !out.isEmpty { y += snap(styles.region.gap) }
        out.append(.init(rid: r.rid, y: y, height: r.height)); y += r.height
    }
    return SheetFrame(regions: out, height: y)
}
