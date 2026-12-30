import Foundation
import RSCanvasCore
import RSFormat

/// オブジェクト 1 つの描き方。大きさを測るのも描くのも、画面と書き出しで同じものを使う。
public struct ObjectArt: Sendable {
    public struct Piece: Equatable, Sendable {
        public var width: Double
        public var height: Double
        public var planes: PlaneList
        public var hotspots: [Hotspot]
        public init(width: Double, height: Double, planes: PlaneList = PlaneList(), hotspots: [Hotspot] = []) {
            self.width = width; self.height = height; self.planes = planes; self.hotspots = hotspots
        }
        public func offsetBy(_ d: Point2D) -> Piece {
            Piece(width: width, height: height, planes: planes.offsetBy(d), hotspots: hotspots.map { Hotspot(frame: $0.frame.offsetBy(d), action: $0.action) })
        }
    }

    public var text: any TextLayouting
    /// 書き出しでは、押すための印を描かない
    public var showsControls: Bool
    /// カードの脚に費用を出す（§5.6 の 5）
    public var showsCost: Bool

    public init(text: any TextLayouting, showsControls: Bool = true, showsCost: Bool = true) {
        self.text = text; self.showsControls = showsControls; self.showsCost = showsCost
    }

    static let pad = 6.0
    static let gap = 3.0

    /// 左上を (0, 0) に置いて描く。`width` は流れの中での幅で、流れないものは自分の大きさを使う。
    public func draw(_ object: SheetObject, width: Double) -> Piece {
        let own = (w: object.size.first ?? 0, h: object.size.count > 1 ? object.size[1] : 0)
        switch object.objectKind {
        case .figure, .image: return picture(object, own.w, own.h)
        case .text: return textBox(object, own.w, own.h)
        case .pick: return pick(object, width)
        case .qa: return question(object, width)
        case .concl: return conclusion(object, width)
        case .audio: return audio(object)
        case .mindmap: return mindmap(object, own.w, own.h)
        case .fill:
            let paint = object.prop("color")?.arrayValue.flatMap { Paint.RGBA($0.compactMap(\.doubleValue)) }.map(Paint.custom) ?? .placeholder
            let box = Rect2D(0, 0, own.w, own.h)
            return Piece(width: own.w, height: own.h, planes: PlaneList(under: [.path(svg: object.text("path"), origin: .zero, bounds: box, paint)]))
        case .tape: return tape(object, own.w, own.h)
        case .link: return link(object, own.w)
        case .figslot: return slot(object, own.w, own.h)
        case nil:
            return Piece(width: own.w, height: own.h, planes: PlaneList(under: [.stroke(Rect2D(0, 0, own.w, own.h), radius: 2, width: 0.75, dash: [3, 3], .secondary)]))
        }
    }

    /// 全体の倍率（§5.1.3）: 「Q」の印と最初の 1 行に畳む。大きさは変えない。
    public func collapsed(_ object: SheetObject, piece: Piece) -> Piece {
        guard object.objectKind == .qa else { return piece }
        var out = piece
        let first = object.text("q.text").split(separator: "\n").first.map(String.init) ?? ""
        let size = min(20.0, max(9.5, piece.height * 0.5))
        out.planes.glyph = [.glyphs(GlyphSpan(text: "Q " + first, origin: Point2D(Self.pad, Self.pad + size), width: piece.width - 2 * Self.pad, size: size, paint: .secondary, emphasis: .heading))]
        out.hotspots = []
        return out
    }

    // MARK: 種類ごと

    private func picture(_ o: SheetObject, _ w: Double, _ h: Double) -> Piece {
        let frame = Rect2D(0, 0, w, h)
        guard let asset = o.asset else {
            return Piece(width: w, height: h, planes: PlaneList(under: [.fill(frame, radius: 2, .placeholder)]))
        }
        var planes = PlaneList(under: [.image(asset: asset, frame, crop: o.crop, rotation: o.rotation)])
        let caption = o.text("caption")
        if !caption.isEmpty {
            let laid = text.layout(smd: caption, width: w, style: .caption, paint: .secondary)
            planes.glyph += laid.items.map { $0.offsetBy(Point2D(0, h + 2)) }
        }
        return Piece(width: w, height: h, planes: planes)
    }

    /// テキストを置いたときの高さ。置く前に、空いている所を探すのに使う。
    public func height(ofText smd: String, width: Double) -> Double {
        text.layout(smd: smd, width: max(20, width - 2 * Self.pad), style: .body, paint: .text).height + 2 * Self.pad
    }
    private func textBox(_ o: SheetObject, _ w: Double, _ h: Double) -> Piece {
        let style = TextStyle(rawValue: o.text("style")) ?? .body
        let paint = o.prop("color")?.arrayValue.flatMap { Paint.RGBA($0.compactMap(\.doubleValue)) }.map(Paint.custom) ?? .text
        let laid = text.layout(smd: o.text("smd"), width: max(20, w - 2 * Self.pad), style: style, paint: paint)
        let height = max(h, laid.height + 2 * Self.pad)
        var under: [DisplayItem] = []
        if style == .note { under.append(.fill(Rect2D(0, 0, w, height), radius: 3, .noteFill)) }
        return Piece(width: w, height: height, planes: PlaneList(under: under, glyph: laid.items.map { $0.offsetBy(Point2D(Self.pad, Self.pad)) }))
    }

    private func pick(_ o: SheetObject, _ width: Double) -> Piece {
        let laid = text.layout(smd: o.text("text"), width: max(20, width - 2 * Self.pad), style: .body, paint: .text)
        let w = o.text("pk") == "term" ? min(width, laid.width + 2 * Self.pad) : width, h = laid.height + 2 * Self.pad
        return Piece(width: w, height: h, planes: PlaneList(under: [.fill(Rect2D(0, 0, w, h), radius: 4, .pickFill)], glyph: laid.items.map { $0.offsetBy(Point2D(Self.pad, Self.pad)) }))
    }

    /// 問答のカード（§5.6）: Q の行、答え、脚。
    private func question(_ o: SheetObject, _ width: Double) -> Piece {
        let inner = width - 2 * Self.pad
        var y = Self.pad, glyph: [DisplayItem] = [], spots: [Hotspot] = []
        let mark = o.lap.map { LapMark.text($0) + " " } ?? ""
        let q = text.layout(smd: "Q" + mark + Smd.escape(o.text("q.text")), width: inner, style: .caption, paint: .secondary)
        glyph += q.items.map { $0.offsetBy(Point2D(Self.pad, y)) }
        y += q.height + Self.gap

        let state = AskState(rawValue: o.text("a.state")) ?? .done
        let answer = o.text("a.smd")
        if !answer.isEmpty {
            let a = text.layout(smd: answer, width: inner, style: .body, paint: .text)
            glyph += a.items.map { $0.offsetBy(Point2D(Self.pad, y)) }
            y += a.height + Self.gap
        }
        var foot: [(String, Hotspot.Action?)] = []
        if let note = state.note { foot.append((note, nil)) }
        if showsControls {
            switch state {
            case .done: foot += [("▶", .speak), ("↻", .retry), ("⋯", .more)]
            case .stale: foot += [("↻", .retry), ("⋯", .more)]
            case .streaming: foot += [("やめる", .cancel)]
            case .queued, .error, .confirm: foot += [("送る", .send), ("やめる", .cancel)]
            }
        }
        if showsCost, state == .done, let cost = o.prop("a.cost_usd")?.doubleValue { foot.append((String(format: "$%.2f", cost), nil)) }
        if !foot.isEmpty {
            var x = Self.pad, height = 0.0
            for (label, action) in foot {
                let l = text.layout(smd: Smd.escape(label), width: inner, style: .caption, paint: action == nil ? .secondary : .link)
                if x + l.width > width - Self.pad, x > Self.pad { break }
                glyph += l.items.map { $0.offsetBy(Point2D(x, y)) }
                if let action { spots.append(Hotspot(frame: Rect2D(x, y, l.width, l.height), action: action)) }
                x += l.width + 14; height = max(height, l.height)
            }
            y += height + Self.gap
        }
        let h = y + Self.pad - Self.gap, frame = Rect2D(0, 0, width, h)
        var under: [DisplayItem] = [.fill(frame, radius: 5, .cardFill)]
        if o.prop("locked")?.boolValue == true { under.append(.stroke(frame, radius: 5, width: 0.75, dash: [], .secondary)) }
        return Piece(width: width, height: h, planes: PlaneList(under: under, glyph: glyph), hotspots: spots)
    }

    /// 結論（§4.7・§15.3.3）: 細い 1 行。仮のもの（ghost・provisional）は薄く、残す・消すを添える。
    private func conclusion(_ o: SheetObject, _ width: Double) -> Piece {
        let state = o.text("state"), isTentative = state == "ghost" || state == "provisional"
        let controls = isTentative && showsControls
        let laid = text.layout(smd: o.text("smd"), width: width - 2 * Self.pad - (controls ? 56 : 0), style: .body, paint: isTentative ? .secondary : .text)
        let h = laid.height + 2 * Self.gap
        var glyph = laid.items.map { $0.offsetBy(Point2D(Self.pad, Self.gap)) }, spots: [Hotspot] = []
        if controls {
            for (label, action, x) in [("残す", Hotspot.Action.keep, width - 54), ("消す", .discard, width - 26)] {
                let l = text.layout(smd: label, width: 40, style: .caption, paint: .link)
                glyph += l.items.map { $0.offsetBy(Point2D(x, Self.gap)) }
                spots.append(Hotspot(frame: Rect2D(x, Self.gap, l.width, l.height), action: action))
            }
        }
        glyph.append(.line([Point2D(1, 1), Point2D(1, h - 1)], width: 1.5, dash: isTentative ? [2, 2] : [], arrow: false, .voice))
        return Piece(width: width, height: h, planes: PlaneList(under: isTentative ? [] : [.fill(Rect2D(0, 0, width, h), radius: 2, .noteFill)], glyph: glyph), hotspots: spots)
    }

    private func audio(_ o: SheetObject) -> Piece {
        let seconds = Int((o.prop("dur")?.doubleValue ?? 0).rounded())
        let name = switch o.text("ak") { case "commentary": "解説"; case "recording": "録音"; case "voiceq": "問いの声"; default: "音声" }
        let label = "▶ " + name + String(format: " %d:%02d", seconds / 60, seconds % 60) + (o.prop("stale")?.boolValue == true ? "（古い）" : "")
        let laid = text.layout(smd: Smd.escape(label), width: 200, style: .caption, paint: .link)
        let w = laid.width + 2 * Self.pad, h = laid.height + 2 * Self.gap, frame = Rect2D(0, 0, w, h)
        return Piece(width: w, height: h, planes: PlaneList(under: [.fill(frame, radius: h / 2, .cardFill)], glyph: laid.items.map { $0.offsetBy(Point2D(Self.pad, Self.gap)) }),
                     hotspots: [Hotspot(frame: frame, action: .play)])
    }

    private func tape(_ o: SheetObject, _ w: Double, _ h: Double) -> Piece {
        let frame = Rect2D(0, 0, w, h), color = o.prop("color")?.arrayValue.flatMap { Paint.RGBA($0.compactMap(\.doubleValue)) } ?? .init(0.98, 0.8, 0.45)
        let isRevealed = o.prop("revealed")?.boolValue == true
        let item: DisplayItem = isRevealed ? .stroke(frame, radius: 2, width: 0.75, dash: [3, 2], .custom(color)) : .fill(frame, radius: 2, .custom(color))
        return Piece(width: w, height: h, planes: PlaneList(overlay: [item]), hotspots: [Hotspot(frame: frame, action: .reveal)])
    }

    private func link(_ o: SheetObject, _ w: Double) -> Piece {
        let to = o.text("to"), label = o.text("label")
        let laid = text.layout(smd: Smd.escape("↗ " + (label.isEmpty ? to : label)), width: max(w, 60), style: .body, paint: .link)
        let rule = DisplayItem.line([Point2D(0, laid.height), Point2D(laid.width, laid.height)], width: 0.5, dash: [], arrow: false, .link)
        return Piece(width: laid.width, height: laid.height, planes: PlaneList(glyph: laid.items + [rule]), hotspots: [Hotspot(frame: Rect2D(0, 0, laid.width, laid.height), action: .open(to))])
    }

    private func slot(_ o: SheetObject, _ w: Double, _ h: Double) -> Piece {
        let laid = text.layout(smd: Smd.escape(o.text("hint")), width: max(20, w - 2 * Self.pad), style: .caption, paint: .secondary)
        return Piece(width: w, height: h, planes: PlaneList(under: [.stroke(Rect2D(0, 0, w, h), radius: 2, width: 0.75, dash: [4, 3], .secondary)], glyph: laid.items.map { $0.offsetBy(Point2D(Self.pad, Self.pad)) }))
    }

    private func mindmap(_ o: SheetObject, _ w: Double, _ h: Double) -> Piece {
        let map = Mindmap(o.props)
        let labels = Dictionary(map.nodes.map { ($0.nid, text.layout(smd: Smd.escape($0.label), width: 130, style: .caption, paint: .text)) }, uniquingKeysWith: { a, _ in a })
        let placed = map.place { id in (labels[id].map { ($0.width + 10, $0.height + 6) }) ?? (20, 14) }
        // 決めた大きさがあれば、その中に収まるように縮める。
        let k = w > 0 && placed.width > w ? w / placed.width : 1
        var under: [DisplayItem] = [], glyph: [DisplayItem] = [], spots: [Hotspot] = []
        for (a, b) in placed.links { glyph.append(.line([a * k, b * k], width: 0.75, dash: [], arrow: false, .rule)) }
        for node in map.nodes {
            guard let f = placed.frames[node.nid], let label = labels[node.nid] else { continue }
            let box = Rect2D(f.x * k, f.y * k, f.width * k, f.height * k)
            under.append(.fill(box, radius: 4 * k, node.isLocked ? .pickFill : .cardFill))
            glyph += label.items.map { $0.offsetBy(Point2D(5, 3)).scaled(by: k).offsetBy(box.origin) }
            spots.append(Hotspot(frame: box, action: .node(node.nid)))
        }
        return Piece(width: placed.width * k, height: max(h, placed.height * k), planes: PlaneList(under: under, glyph: glyph), hotspots: spots)
    }
}

/// 問答の状態（§4.7 の `a.state`）。`confirm` は予算の確認待ちで、ファイルには `queued` として書く。
public enum AskState: String, Sendable, CaseIterable {
    case queued, streaming, done, error, stale, confirm
    var note: String? {
        switch self {
        case .queued: "送信待ち"
        case .streaming: "…"
        case .error: "失敗しました"
        case .stale: "古い答え"
        case .confirm: "予算を超えます"
        case .done: nil
        }
    }
}

/// 周回の印（①②③…）。
public enum LapMark {
    public static func text(_ lap: Int) -> String {
        (1...20).contains(lap) ? String(UnicodeScalar(0x2460 + UInt32(lap) - 1)!) : "(\(lap))"
    }
}

/// SMD（§4.10）の記号を、そのままの文字にする。
public enum Smd {
    public static func escape(_ s: String) -> String {
        var out = ""
        for c in s {
            if "\\[{*_$｜《".contains(c) { out.append("\\") }
            out.append(c)
        }
        return out
    }
}

extension DisplayItem {
    /// 原点を中心に縮める（線の太さと文字も）。
    func scaled(by k: Double) -> DisplayItem {
        func r(_ x: Rect2D) -> Rect2D { Rect2D(x.x * k, x.y * k, x.width * k, x.height * k) }
        switch self {
        case .fill(let f, let radius, let p): return .fill(r(f), radius: radius * k, p)
        case .stroke(let f, let radius, let w, let dash, let p): return .stroke(r(f), radius: radius * k, width: w * k, dash: dash.map { $0 * k }, p)
        case .line(let pts, let w, let dash, let arrow, let p): return .line(pts.map { $0 * k }, width: w * k, dash: dash.map { $0 * k }, arrow: arrow, p)
        case .glyphs(var g):
            g.origin = g.origin * k; g.width *= k; g.size *= k; g.offsets = g.offsets.map { $0 * k }
            return .glyphs(g)
        case .image(let a, let f, let c, let rot): return .image(asset: a, r(f), crop: c, rotation: rot)
        case .path, .pdfPage: return self
        }
    }
}
