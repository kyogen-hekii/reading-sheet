import Foundation

/// いま使うアンカー（§4.8「有効なアンカーの決め方」）。
public enum EffectiveAnchor: Equatable, Sendable {
    /// そのまま使う。
    case use(Anchor, rid: String)
    /// ほかの版に付いている。§7.7 の付け替え（`RKTypeset.reanchor`）で `to` の版に移してから使う。
    /// `to` が nil なのは、リージョンに版が無くなった場合（初版の採用を undo した、など）。
    case reanchor(from: Anchor, rid: String, to: String?)
    /// 解けるアンカーが 1 つも無い。余白置き場に表示する。`rid` は書いたときのリージョン。
    case margin(rid: String)

    /// 今そのストローク（オブジェクト）が属するリージョン。
    public var rid: String {
        switch self {
        case .use(_, let rid), .reanchor(_, let rid, _), .margin(let rid): return rid
        }
    }
}

extension SheetState {
    /// - Parameter isResolvable: 今のレイアウトで解けるか。`Placement.resolve` が nil を返すものを false にする。
    ///   ほかの版に付いたアンカーは今のレイアウトでは調べられないので、尋ねない。
    public func effectiveAnchor(ofStroke sid: UUID, isResolvable: (Anchor) -> Bool = { _ in true }) -> EffectiveAnchor? {
        guard let stroke = stroke(sid) else { return nil }
        return effectiveAnchor(stroke.anchors, born: stroke.bornRegion, visited: [], isResolvable)
    }

    public func effectiveAnchor(ofObject oid: UUID, isResolvable: (Anchor) -> Bool = { _ in true }) -> EffectiveAnchor? {
        effectiveAnchor(ofObject: oid, visited: [], isResolvable)
    }

    private func effectiveAnchor(
        ofObject oid: UUID, visited: Set<UUID>, _ isResolvable: (Anchor) -> Bool
    ) -> EffectiveAnchor? {
        guard let object = object(oid) else { return nil }
        return effectiveAnchor(object.anchors, born: object.bornRegion, visited: visited.union([oid]), isResolvable)
    }

    private func effectiveAnchor(
        _ versions: [AnchorVersion], born: String, visited: Set<UUID>, _ isResolvable: (Anchor) -> Bool
    ) -> EffectiveAnchor {
        // 新しい順。解けないと分かったものを外しながら、同じ規則で選び直す。
        var rest = versions
        while let newest = rest.first {
            // 属するリージョンは、いちばん新しいアンカーで決まる。別のリージョンへ動かした後で、
            // 前のリージョンの版が変わっても引き戻されない。
            guard let rid = region(of: newest.anchor, visited: visited) else {
                rest.removeFirst()
                continue
            }
            let chosen: AnchorVersion
            let current = currentEdition(of: rid)
            if newest.eid != nil, newest.eid != current,
                let onCurrent = rest.first(where: { $0.eid != nil && $0.eid == current && $0.anchor.rid == rid })
            {
                // 現在の版に付いたものがあれば、版の違う新しいアンカーよりそちらを使う（前の版に戻したときなど）。
                // それより新しい「版を持たないアンカー」があれば、そちらを使う。
                chosen = rest.first { $0.eid == nil && onCurrent.stamp < $0.stamp && region(of: $0.anchor, visited: visited) != nil } ?? onCurrent
            } else {
                chosen = newest
            }
            let chosenRegion = region(of: chosen.anchor, visited: visited) ?? rid
            if let eid = chosen.eid, eid != currentEdition(of: chosenRegion) {
                return .reanchor(from: chosen.anchor, rid: chosenRegion, to: currentEdition(of: chosenRegion))
            }
            if isResolvable(chosen.anchor) { return .use(chosen.anchor, rid: chosenRegion) }
            rest.removeAll { $0.stamp == chosen.stamp && $0.eid == chosen.eid }
        }
        return .margin(rid: born)
    }

    /// アンカーのリージョン。付いていたオブジェクトが消えている、付き先が輪になっている、知らない種類、なら nil。
    private func region(of anchor: Anchor, visited: Set<UUID>) -> String? {
        switch anchor.target {
        case .region, .block, .text:
            return anchor.rid
        case .object(let oid, _, _, _):
            guard !visited.contains(oid) else { return nil }
            return effectiveAnchor(ofObject: oid, visited: visited) { _ in true }?.rid
        case .unknown:
            return nil
        }
    }
}
