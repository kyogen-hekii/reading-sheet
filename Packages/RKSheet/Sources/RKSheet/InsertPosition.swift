import Foundation
import RSFormat

/// 問答や結論のカードを入れる所（§5.6「差し込み位置」）。
public enum InsertPosition: Equatable, Sendable {
    /// 印刷の流れの中。`after` のブロックの直後。nil なら流れの末尾（拾い帯の前）
    case flow(rid: String, eid: String, after: String?)
    /// 拾い帯。`after` の拾いの直後。nil なら帯の末尾
    case strip(rid: String, after: UUID?)
    /// 自由に置いたオブジェクトの下
    case below(oid: UUID, rid: String)

    public var rid: String {
        switch self {
        case .flow(let rid, _, _), .strip(let rid, _), .below(_, let rid): return rid
        }
    }
}

/// カードを作る op に入れる値。
public struct CardPlacement: Equatable, Sendable {
    public struct Insertion: Equatable, Sendable {
        public var eid: String
        public var after: String?
    }
    public var rid: String
    public var anchor: Anchor
    /// 幅は段の幅。高さは中身で決まるので 0
    public var size: [Double]
    public var z: String
    public var lap: Int?
    /// 版のあるリージョンでは、`ed.insert` で流れに入れる
    public var insertion: Insertion?

    /// 流れに入れる op。カードを作る op と同じグループに入れること（1 回の undo で両方戻る）。
    public func insertOp(oid: UUID, kind: String) -> OpBody? {
        insertion.map {
            .edInsert(
                EditionInsert(rid: rid, eid: $0.eid, iid: "i-" + RSID.random(8), after: $0.after, kind: kind == "qa" ? "qa" : "obj", ref: oid, height: nil))
        }
    }
}

extension SheetModel {
    /// カードの入る所を決める（§3.4 の `RKSheet.insertPosition(for:)`）。
    ///
    /// - 対象が複数あれば、行き先の決まる最初のものに従う。どれも決まらなければ「対象なし」と同じ。
    /// - 前の版のブロックを指していたら、現在の版で `bid` の同じものを探す（残した内容は `bid` を引き継ぐ。§4.3）。
    /// - 版の無いリージョンには流れが無いので、「流れの末尾」の代わりに拾い帯の末尾に置く。
    /// - Parameter region: 今いるリージョン（対象なしのときに使う）
    public func insertPosition(for targets: [SourceRef], in region: String) -> InsertPosition {
        let strips = strips()
        for target in targets {
            if let found = position(target, region, strips) { return found }
        }
        return end(of: region)
    }

    /// 流れの末尾。版が無ければ拾い帯の末尾。
    private func end(of rid: String) -> InsertPosition {
        state.currentEdition(of: rid).map { .flow(rid: rid, eid: $0, after: nil) } ?? .strip(rid: rid, after: nil)
    }

    private func position(_ target: SourceRef, _ region: String, _ strips: [String: [StripItem]]) -> InsertPosition? {
        func inFlow(_ rid: String, _ ref: SourceRef) -> InsertPosition? {
            guard let eid = state.currentEdition(of: rid), let block = prints[rid]?.block(showing: ref, objects: { state.object($0)?.source }) else { return nil }
            return .flow(rid: rid, eid: eid, after: block.bid)
        }
        /// 帯の中の、その出典の拾い
        func inStrip(_ rid: String, _ ref: SourceRef) -> InsertPosition? {
            let picks = (strips[rid] ?? []).filter { $0.kind != .card }.map(\.object)
            return Self.pick(for: [ref], in: picks).map { .strip(rid: rid, after: $0) }
        }

        switch target {
        case .printed(let sheet, let rid, _, _):
            guard sheet == sheetID, state.region(rid) != nil else { return nil }
            return inFlow(rid, target) ?? end(of: rid)
        case .object(let oid):
            guard let object = state.object(oid), let anchor = state.effectiveAnchor(ofObject: oid) else { return nil }
            let rid = anchor.rid
            if let insert = state.inserts(in: rid).first(where: { $0.ref == oid }), let eid = insert.eid {
                // 同じブロックへの差し込みは書いた順に並ぶので、新しいカードはその後ろに来る。
                return .flow(rid: rid, eid: eid, after: insert.after)
            }
            if let found = inFlow(rid, target) { return found }
            if let item = strips[rid]?.first(where: { $0.oid == oid }) {
                return .strip(rid: rid, after: item.kind == .card ? Self.pick(for: object.targets, in: strips[rid]!.map(\.object)) : oid)
            }
            // 織り込まれた拾いや問答は、織り込んだ先のブロックの後ろ。
            if object.props["woven_into"]?["eid"]?.stringValue == state.currentEdition(of: rid), let eid = state.currentEdition(of: rid),
                let bid = object.props["woven_into"]?["bid"]?.stringValue
            {
                return .flow(rid: rid, eid: eid, after: bid)
            }
            return object.kind == "pick" ? end(of: rid) : below(object, rid)
        case .block, .figure, .chapter:
            if let found = inFlow(region, target) ?? inStrip(region, target) { return found }
            // シートに貼った図。今のリージョンに無ければ、ほかのリージョンにあるものは使わない（答えが画面の外に出るため）。
            let placed = state.objects.last { $0.source == target && $0.kind != "pick" && state.effectiveAnchor(ofObject: $0.oid)?.rid == region }
            return placed.map { below($0, region) }
        case .other: return nil
        }
    }

    /// 同じものについて続けて問うたときは、前のカードの下に重ねずに並べる。
    private func below(_ object: SheetObject, _ rid: String) -> InsertPosition {
        let last = state.objects.last { card in
            guard card.kind == "qa" || card.kind == "concl", card.oid != object.oid, card.isShown,
                card.targets.contains(where: { $0 == .object(object.oid) || (object.source != nil && $0 == object.source) }),
                case .use(let anchor, rid)? = state.effectiveAnchor(ofObject: card.oid)
            else { return false }
            switch anchor.target {
            case .region(_, let band, _, _, _): return band != .picks
            case .object: return true
            default: return false
            }
        }
        return .below(oid: last?.oid ?? object.oid, rid: rid)
    }

    /// 決まった所に置くための値。
    /// - Parameter gap: 自由に置いたオブジェクトとの間隔
    public func placement(at position: InsertPosition, geometry: SheetManifest.Geometry, gap: Double = 8) -> CardPlacement {
        var anchor = Anchor(.region(rid: position.rid, band: .picks, x: 0, y: 0, eid: nil))
        var insertion: CardPlacement.Insertion?
        switch position {
        case .flow(let rid, let eid, let after):
            insertion = .init(eid: eid, after: after)
            // 清書し直したときに行き先を探せるよう、対象のブロックに付ける（§7.7 の付け替えの 5）。
            // 付ける先が無ければ帯に付けておく。次の版で残されなかったときは、拾い帯に出る。
            if let after { anchor = Anchor(.block(rid: rid, eid: eid, bid: after, dx: 0, dy: 0, figure: nil)) }
        case .strip: break
        case .below(let oid, _):
            guard let object = state.object(oid) else { break }
            let height = (object.size.count > 1 ? object.size[1] : 0) + gap
            if case .use(let base, _)? = state.effectiveAnchor(ofObject: oid), case .region(let rid, let band, let x, let y, nil) = base.target {
                anchor = Anchor(.region(rid: rid, band: band, x: x, y: y + height, eid: nil))
            } else {
                // 印刷のブロックなどに付いたものの場所は、組んでみないと分からない。そのオブジェクトに付ける。
                anchor = Anchor(.object(oid: oid, dx: 0, dy: height, figure: nil))
            }
        }
        return CardPlacement(
            rid: position.rid, anchor: anchor, size: [geometry.width - 2 * geometry.margin, 0], z: state.frontZ,
            lap: state.currentLap?.number, insertion: insertion)
    }

    /// これに満たない確度の場所には、結論を置かない（§15.3.3 の提案値）。
    static let enoughConfidence = 0.6

    /// 会話の結論を置く所（§15.3.3 の「落とす場所の決め方」）。
    /// - Parameters:
    ///   - target: LLM が候補の中から選んだ場所。候補に無かったものは、先に捨てておくこと
    ///   - confidence: 0.6 に満たなければ使わず、スレッドのカードの直後に置く
    ///   - region: `target` の属するリージョン（`Candidate.rid`）。会話をした章とは違うことがある
    public func conclusionPosition(target: SourceRef?, confidence: Double, thread: String, in region: String) -> InsertPosition {
        if let target, confidence >= Self.enoughConfidence { return insertPosition(for: [target], in: region) }
        guard let card = state.objects.last(where: { $0.kind == "qa" && $0.props["thread"]?.stringValue == thread }) else { return end(of: region) }
        return insertPosition(for: [.object(card.oid)], in: region)
    }
}
