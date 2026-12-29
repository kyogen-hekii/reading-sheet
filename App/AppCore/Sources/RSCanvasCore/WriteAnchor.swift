import Foundation
import RSFormat

/// 書いたときの付き先の決め方（DESIGN.md §4.8）。
///
/// 上から順に試す 6 つの規則だけでできていて、同じ入力からは同じアンカーになる。
public enum WriteAnchor {
    /// 数値はどれも【新規提案】。M3 の付け替えの試験で調整する。
    public struct Rules: Sendable {
        /// 同じまとまりとみなす間隔（秒）と距離（pt）。`RKTypeset.Grouping` と同じ値（§7.7 の 3）
        public var groupSeconds = 2.0
        public var groupDistance = 24.0
        /// 横長とみなす、幅と高さの比
        public var flatRatio = 3.0
        /// 行の下どこまでを下線とみなすか
        public var underlineReach = 6.0
        public init() {}
    }

    /// 付き先を決めたいストローク（オブジェクトも同じ形で渡せる）。座標はリージョンのローカル座標。
    public struct Item: Equatable, Sendable {
        /// ストロークの原点 `O`（§4.6）
        public var origin: Point2D
        public var bounds: Rect2D
        public var isMarker: Bool
        /// 書き始めと書き終わり（UNIX 秒）
        public var start: Double
        public var end: Double
        public init(origin: Point2D, bounds: Rect2D, isMarker: Bool = false, start: Double = 0, end: Double = 0) {
            self.origin = origin; self.bounds = bounds; self.isMarker = isMarker; self.start = start; self.end = end
        }
    }

    /// 直前に書いたストローク。
    public struct Previous: Equatable, Sendable {
        public var rid: String
        public var anchor: Anchor
        public var bounds: Rect2D
        public var end: Double
        public init(rid: String, anchor: Anchor, bounds: Rect2D, end: Double) {
            self.rid = rid; self.anchor = anchor; self.bounds = bounds; self.end = end
        }
    }

    /// - Parameter excluding: 付き先にしないオブジェクト（自分自身と、一緒に動かしているもの）
    public static func decide(
        _ item: Item, in region: RegionScene, previous: Previous? = nil, excluding: Set<UUID> = [], rules: Rules = Rules()
    ) -> Anchor {
        // 1. 直前のストロークと同じまとまり
        if let previous, previous.rid == region.rid, item.start - previous.end <= rules.groupSeconds, item.start >= previous.end - rules.groupSeconds,
            item.bounds.distance(to: previous.bounds) <= rules.groupDistance,
            let same = attach(item.origin, to: previous.anchor, in: region)
        {
            return same
        }
        let center = item.bounds.center
        let objects = region.objects.filter { !excluding.contains($0.oid) }
        // 2. 図の枠か、図・画像のオブジェクトの中。上に重なっているオブジェクトを先に見る
        if let picture = objects.last(where: { $0.isPicture && $0.contains(center) }) {
            return Anchor(.object(oid: picture.oid, dx: item.origin.x - picture.frame.x, dy: item.origin.y - picture.frame.y,
                                  figure: position(item.origin, in: picture.frame)))
        }
        if let eid = region.eid, let block = region.blocks.last(where: { $0.figure?.contains(center) == true }), let figure = block.figure {
            return Anchor(.block(rid: region.rid, eid: eid, bid: block.bid, dx: item.origin.x - block.frame.x, dy: item.origin.y - block.frame.y,
                                 figure: position(item.origin, in: figure)))
        }
        // 3. マーカーか横長の線で、文字の行に重なるか、すぐ下
        let isFlat = item.bounds.width >= rules.flatRatio * max(item.bounds.height, 0.1)
        if item.isMarker || isFlat, let text = textAnchor(item, in: region, rules) { return text }
        // 4. ほかのオブジェクトの中
        if let object = objects.last(where: { $0.contains(center) }) {
            return Anchor(.object(oid: object.oid, dx: item.origin.x - object.frame.x, dy: item.origin.y - object.frame.y, figure: nil))
        }
        // 5. 印刷のブロックの縦の範囲（左右の余白を含む）。要素があれば要素、横に並ぶなら近い方
        if let eid = region.eid, let block = nearestBlock(center, in: region) {
            return Anchor(.block(rid: region.rid, eid: eid, bid: block.bid, dx: item.origin.x - block.frame.x, dy: item.origin.y - block.frame.y, figure: nil))
        }
        // 6. いる帯
        return bandAnchor(item.origin, center: center, in: region)
    }

    /// 付き先を変えずに、原点が `origin` になるアンカーを作る。付き先が今のレイアウトに無ければ nil。
    public static func attach(_ origin: Point2D, to anchor: Anchor, in region: RegionScene) -> Anchor? {
        switch anchor.target {
        case .region(let rid, let band, _, _, let eid):
            guard rid == region.rid else { return nil }
            guard let base = band.map({ region.bands[$0]?.origin }) ?? Point2D.zero else { return nil }
            return Anchor(.region(rid: rid, band: band, x: origin.x - base.x, y: origin.y - base.y, eid: eid))
        case .block(let rid, let eid, let bid, _, _, let figure):
            guard rid == region.rid, eid == region.eid, let block = region.block(bid) else { return nil }
            let offset = origin - block.frame.origin
            if figure != nil {
                guard let frame = block.figure else { return nil }
                return Anchor(.block(rid: rid, eid: eid, bid: bid, dx: offset.x, dy: offset.y, figure: position(origin, in: frame)))
            }
            return Anchor(.block(rid: rid, eid: eid, bid: bid, dx: offset.x, dy: offset.y, figure: nil))
        case .text(let rid, let eid, let bid, let range, let quote, _, _):
            guard rid == region.rid, eid == region.eid, let base = region.block(bid)?.cellOrigin(at: range.lowerBound) else { return nil }
            return Anchor(.text(rid: rid, eid: eid, bid: bid, range: range, quote: quote, dx: origin.x - base.x, dy: origin.y - base.y))
        case .object(let oid, _, _, let figure):
            guard let frame = region.object(oid)?.frame else { return nil }
            return Anchor(.object(oid: oid, dx: origin.x - frame.x, dy: origin.y - frame.y, figure: figure == nil ? nil : position(origin, in: frame)))
        case .unknown:
            return nil
        }
    }

    /// 図の中の位置。`fw` は今の図の幅（後で図の大きさが変わったときの倍率の基準）。
    static func position(_ p: Point2D, in frame: Rect2D) -> Anchor.FigurePosition {
        Anchor.FigurePosition(u: frame.width > 0 ? (p.x - frame.x) / frame.width : 0, v: frame.height > 0 ? (p.y - frame.y) / frame.height : 0,
                              fw: frame.width)
    }

    private static func textAnchor(_ item: Item, in region: RegionScene, _ rules: Rules) -> Anchor? {
        guard let eid = region.eid else { return nil }
        let b = item.bounds
        var best: (block: RegionScene.Block, line: RegionScene.Line, cells: [RegionScene.Cell], gap: Double)?
        for block in region.blocks {
            for line in block.lines {
                let gap = max(0, b.y - line.frame.maxY, line.frame.y - b.maxY)
                let isBelow = b.center.y >= line.frame.maxY
                guard gap == 0 || (isBelow && gap <= rules.underlineReach) else { continue }
                let cells = line.cells.filter { $0.x + $0.width / 2 >= b.x && $0.x + $0.width / 2 <= b.maxX }
                guard !cells.isEmpty else { continue }
                // 行の下に引いた線は、次の行の上端に重なることがある。中心がいちばん近い行を選ぶ。
                let score = abs(line.frame.center.y - b.center.y) - (isBelow ? line.frame.height / 2 : 0)
                if best == nil || score < best!.gap { best = (block, line, cells, score) }
            }
        }
        guard let best, let first = best.cells.map(\.index).min(), let end = best.cells.map(\.end).max(),
            let base = best.block.cellOrigin(at: first)
        else { return nil }
        let scalars = Array(best.block.text.unicodeScalars)
        guard first < end, end <= scalars.count else { return nil }
        var quote = String.UnicodeScalarView()
        quote.append(contentsOf: scalars[first..<end])
        return Anchor(.text(rid: region.rid, eid: eid, bid: best.block.bid, range: first..<end, quote: String(quote),
                            dx: item.origin.x - base.x, dy: item.origin.y - base.y))
    }

    private static func nearestBlock(_ p: Point2D, in region: RegionScene) -> RegionScene.Block? {
        let candidates = region.blocks.filter { $0.frame.y <= p.y && p.y <= $0.frame.maxY }
        let parents = Set(candidates.compactMap(\.parent))
        // いちばん内側のもの（候補の中に子がいないもの）から、横の距離が近い順。
        return candidates.filter { !parents.contains($0.bid) }.min {
            max(0, $0.frame.x - p.x, p.x - $0.frame.maxX) < max(0, $1.frame.x - p.x, p.x - $1.frame.maxX)
        }
    }

    static func bandAnchor(_ origin: Point2D, center: Point2D, in region: RegionScene) -> Anchor {
        // 帯の並び（§4.11）。帯のすき間と下端の外は、下にある帯（最後は自由領域）に入れる。
        let order: [Anchor.Band] = [.head, .picks, .margin, .free]
        let band = order.first { region.bands[$0].map { $0.height > 0 && center.y <= $0.maxY } ?? false }
            ?? (region.bands[.free] != nil ? .free : nil)
        let base = band.flatMap { region.bands[$0]?.origin } ?? .zero
        return Anchor(.region(rid: region.rid, band: band, x: origin.x - base.x, y: origin.y - base.y, eid: nil))
    }
}
