import Foundation
import RSFormat

/// リージョンの段（§15.3.2）。版の採用から決まる派生の値で、どこにも保存しない。
public enum RegionPhase: String, Sendable {
    /// 版が無い（拾い帯・カード・手書きだけ）
    case material
    /// 最初の版を採用した
    case first
    /// 2 回目以降の版を採用した
    case revised
}

/// シートの段（§15.3.2）。
public enum SheetPhase: String, Sendable {
    /// まだ版の無い章がある
    case draft
    /// すべての章に版があり、どれも最初の版
    case firstComplete = "first_complete"
    case growing
}

/// 採用中の版の後に増えた材料（§7.7 の「拾い・問答が 5 つ以上増えた」の数）。
public struct RegionMaterial: Equatable, Sendable {
    public var picks = 0
    public var qas = 0
    /// 会話の結論
    public var conclusions = 0
    public var total: Int { picks + qas + conclusions }
    public init(picks: Int = 0, qas: Int = 0, conclusions: Int = 0) { self.picks = picks; self.qas = qas; self.conclusions = conclusions }
}

/// 運び方の条件と、画面の印に使う今の状態（§15.4.4 の変数）。
public struct SheetFacts: Equatable, Sendable {
    public struct RegionFacts: Equatable, Sendable {
        public var phase: RegionPhase
        public var material: RegionMaterial
        public var edition: String?
    }
    public struct Thread: Equatable, Sendable {
        /// 往復の数（続けて問うた分も数える）
        public var turns: Int
        /// 別々の対象の数
        public var targets: Int
    }
    /// 始まる前は 0
    public var lap: Int
    public var lapKind: String?
    public var chaptersTotal: Int
    public var regions: [String: RegionFacts]
    public var phase: SheetPhase
    public var threads: [String: Thread]
}

extension SheetModel {
    /// - Parameter edition: 版の `edition.json`。まだ届いていなければ nil
    public func facts(edition: (String) -> EditionMeta?) -> SheetFacts {
        var regions: [String: SheetFacts.RegionFacts] = [:]
        /// この時刻より後に作ったものが、版に入っていない材料
        var since: [String: Int64] = [:]
        for region in state.regions {
            guard let adoption = state.currentAdoption(of: region.rid) else {
                regions[region.rid] = .init(phase: .material, material: .init(), edition: nil)
                continue
            }
            let meta = edition(adoption.eid)
            // 前の版に戻したときも、その版ができた後のものが「まだ入っていない材料」になる。
            since[region.rid] = meta.flatMap { Timestamp.parse($0.createdAt) } ?? adoption.adoptedAt.wallMS
            let isFirst = meta.map { $0.parent == nil } ?? (adoption.previous == nil)
            regions[region.rid] = .init(phase: isFirst ? .first : .revised, material: .init(), edition: adoption.eid)
        }
        for object in state.objects where ["pick", "qa", "concl"].contains(object.kind) && object.props["state"] != "ghost" {
            guard let rid = state.effectiveAnchor(ofObject: object.oid)?.rid, regions[rid] != nil, object.createdAt.wallMS > since[rid] ?? .min
            else { continue }
            switch object.kind {
            case "pick": regions[rid]!.material.picks += 1
            case "qa": regions[rid]!.material.qas += 1
            default: regions[rid]!.material.conclusions += 1
            }
        }

        let chapters = SheetStructure.chapters(state).compactMap { regions[$0.rid]?.phase }
        let phase: SheetPhase =
            chapters.isEmpty || chapters.contains(.material) ? .draft : chapters.contains(.revised) ? .growing : .firstComplete
        return SheetFacts(
            lap: state.currentLap?.number ?? 0, lapKind: state.currentLap?.kind, chaptersTotal: chapters.count, regions: regions, phase: phase,
            threads: threads())
    }

    /// 問答のスレッド（§15.3.3）。
    public func threads() -> [String: SheetFacts.Thread] {
        var turns: [String: Int] = [:], targets: [String: Set<SourceRef>] = [:]
        for card in state.objects where card.kind == "qa" {
            guard let thread = card.props["thread"]?.stringValue else { continue }
            turns[thread, default: 0] += 1 + (card.props["turns"]?.objectValue?.count ?? 0)
            targets[thread, default: []].formUnion(card.targets)
        }
        return turns.reduce(into: [:]) { $0[$1.key] = .init(turns: $1.value, targets: targets[$1.key]?.count ?? 0) }
    }
}
