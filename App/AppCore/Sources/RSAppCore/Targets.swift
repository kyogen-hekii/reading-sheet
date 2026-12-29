import Foundation
import RKTypeset
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// 触った所・選んだものが、何を指しているか（§5.6 の「対象の決め方」、§5.8 の範囲）。
extension SheetDocument {
    /// ブロックの出典。本の出典があればそれ、無ければ、このシートのこのブロック。
    private func uri(rid: String, bid: String, eid: String) -> String {
        let node = resources.docs[eid]?.nodes.first { $0.meta.bid == bid }
        return node?.meta.src.first { $0.hasPrefix("kocr://") } ?? "rs://sheet/\(session.manifest.sheetID.rsString)/r/\(rid)/b/\(bid)"
    }

    /// 指で触れた点が指すもの。上にあるオブジェクト、いちばん内側のブロック、リージョンの順。
    public func target(rid: String, at p: Point2D) -> AskCard.Target {
        guard let region = composed.regions[rid]?.scene else { return .region(rid: rid) }
        if let o = region.topObject(at: p) { return target(rid: rid, object: o.oid) }
        guard let eid = region.eid, let block = region.blocks.last(where: { $0.frame.contains(p) }) else { return .region(rid: rid) }
        if let figure = block.figure, figure.contains(p) { return .figure(rid: rid, bid: block.bid, uri: uri(rid: rid, bid: block.bid, eid: eid)) }
        return .block(rid: rid, bid: block.bid, uri: uri(rid: rid, bid: block.bid, eid: eid))
    }
    public func target(rid: String, object oid: UUID) -> AskCard.Target {
        guard let o = session.state.object(oid) else { return .region(rid: rid) }
        switch o.objectKind {
        case .pick: return .pick(rid: rid, oid: oid)
        case .figure, .image: return o.asset.flatMap { sha in session.state.assets.first { $0.sha256 == sha }?.src }.map { .figure(rid: rid, bid: nil, uri: $0) } ?? .object(rid: rid, oid: oid)
        default: return .object(rid: rid, oid: oid)
        }
    }
    /// 保存したカードが、何について聞いたものか（作り直し・送り直し）。もう無ければリージョン。
    public func target(ofCard card: UUID) -> AskCard.Target? {
        guard let o = session.state.object(card), let rid = session.state.effectiveAnchor(ofObject: card)?.rid else { return nil }
        guard let first = o.prop("targets")?.arrayValue?.first, let ref = first["ref"]?.stringValue else { return .region(rid: rid) }
        let last = String(ref.split(separator: "/").last ?? "")
        switch first["kind"]?.stringValue {
        case "pick": return UUID(rsString: last).flatMap { session.state.isObjectAlive($0) ? .pick(rid: rid, oid: $0) : nil } ?? .region(rid: rid)
        case "object": return UUID(rsString: last).flatMap { session.state.isObjectAlive($0) ? .object(rid: rid, oid: $0) : nil } ?? .region(rid: rid)
        case let kind? where kind == "block" || kind == "figure":
            let eid = composed.regions[rid]?.scene.eid
            let bid = eid.flatMap { e in resources.docs[e]?.nodes.first { uri(rid: rid, bid: $0.meta.bid, eid: e) == ref }?.meta.bid }
            if kind == "figure" { return .figure(rid: rid, bid: bid, uri: ref) }
            return bid.map { .block(rid: rid, bid: $0, uri: ref) } ?? .region(rid: rid)
        default: return .region(rid: rid)
        }
    }
    /// 選んだもの。オブジェクトがあればいちばん上のもの、手書きだけなら、その下にあるブロック。
    public func target(of s: Selection) -> AskCard.Target? {
        for region in composed.scene.regions {
            if let o = region.objects.last(where: { s.objectIDs.contains($0.oid) }) { return target(rid: region.rid, object: o.oid) }
        }
        guard let box = bounds(of: s), let (rid, p) = locate(box.center) else { return nil }
        return target(rid: rid, at: p)
    }
    /// 囲んだ範囲。中心が入っているいちばん大きいもの。
    public func target(rid: String, circle: [Point2D]) -> AskCard.Target {
        guard circle.count > 2, let region = composed.regions[rid]?.scene else { return .region(rid: rid) }
        func area(_ r: Rect2D) -> Double { r.width * r.height }
        if let o = region.objects.filter({ Lasso.contains(circle, $0.frame.center) }).max(by: { area($0.frame) < area($1.frame) }) { return target(rid: rid, object: o.oid) }
        if let b = region.blocks.filter({ Lasso.contains(circle, $0.frame.center) }).max(by: { area($0.frame) < area($1.frame) }) {
            return .block(rid: rid, bid: b.bid, uri: uri(rid: rid, bid: b.bid, eid: region.eid ?? ""))
        }
        let xs = circle.map(\.x), ys = circle.map(\.y)
        return target(rid: rid, at: Point2D((xs.min()! + xs.max()!) / 2, (ys.min()! + ys.max()!) / 2))
    }
    /// 対象を光らせる枠（リージョンの座標）。
    public func frame(of target: AskCard.Target) -> Rect2D? {
        guard let region = composed.regions[target.rid]?.scene else { return nil }
        switch target {
        case .block(_, let bid, _): return region.block(bid)?.frame
        case .figure(_, let bid?, _): return region.block(bid).map { $0.figure ?? $0.frame }
        case .figure(_, nil, let uri):
            return region.objects.first { o in session.state.object(o.oid)?.asset.map { sha in session.state.assets.contains { $0.sha256 == sha && $0.src == uri } } ?? false }?.frame
        case .pick(_, let oid), .object(_, let oid): return region.object(oid)?.frame
        case .region: return nil
        }
    }

    /// 触れた所の操作（▶ ↻ ⋯ など）。
    public func hotspot(rid: String, at p: Point2D, scale: Double) -> (oid: UUID, action: Hotspot.Action)? {
        guard let spots = composed.regions[rid]?.hotspots, let hit = Hotspot.hit(spots.map(\.spot), at: p, scale: scale) else { return nil }
        return spots.first { $0.spot == hit }.map { ($0.oid, $0.spot.action) }
    }

    /// 点の、すぐ上にあるいちばん外のブロック（「余白を開く」で空きを入れる所）。
    public func blockAbove(rid: String, _ p: Point2D) -> String? {
        composed.regions[rid]?.scene.blocks.filter { $0.parent == nil && $0.frame.center.y <= p.y }.max { $0.frame.maxY < $1.frame.maxY }?.bid
    }
    @discardableResult public func openSpace(rid: String, at p: Point2D) -> [Op] {
        guard let region = composed.regions[rid]?.scene, let body = ObjectFactory.openSpace(after: blockAbove(rid: rid, p), in: region) else { return [] }
        return session.append([body])
    }

    /// その点のある節。版が無ければ nil。
    public func section(rid: String, at p: Point2D) -> String? {
        guard let region = composed.regions[rid]?.scene, let eid = region.eid, let doc = resources.docs[eid] else { return nil }
        let above = region.blocks.filter { $0.frame.y <= p.y }.map(\.bid)
        return doc.sections.last { s in s.blocks.contains { above.contains($0.meta.bid) } }?.sid ?? doc.sections.first?.sid
    }

    /// 節を、読む幅で組み直したもの（§5.1.4。書き込みは入らない）。
    public func reading(rid: String, sid: String, width: Double) -> (planes: PlaneList, height: Double)? {
        guard let eid = composed.regions[rid]?.scene.eid, let doc = resources.docs[eid], let section = doc.sections.first(where: { $0.sid == sid }) else { return nil }
        let sizes = resources.sizes(objects: session.state.objects)
        let layout = focusLayout(section, width: width, styles: composer.styles, eid: eid, rid: rid, resources: LayoutResources(sizes: sizes, metrics: composer.metrics))
        let planes = PrintArt(styles: composer.styles.focused()).draw(layout) { [session, resources] ref in
            ref.hasPrefix("obj:") ? UUID(rsString: String(ref.dropFirst(4))).flatMap { session.state.object($0)?.asset } : resources.figures[ref]
        }
        return (planes, layout.height)
    }
}
