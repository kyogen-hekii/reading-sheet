import Foundation
import RKTypeset
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// 周回のふりかえり（§15.3.4）。見るだけのもので、ここから型を作ることは無い。
public struct LapDigest: Equatable, Sendable {
    /// 型なしで組まれ、直しなしに採用された節
    public struct Part: Equatable, Sendable {
        public var rid: String
        public var sid: String
        public var title: String
    }
    /// 使われた型と、採用された節の数
    public struct Used: Equatable, Sendable {
        public var id: String
        public var sections: Int
        /// 赤ペンの入ったリージョンで使われていた
        public var isCorrected: Bool
    }
    public var lap: Int
    public var picks = 0
    public var questions = 0
    public var conclusions = 0
    /// 採用した版の数
    public var editions = 0
    public var used: [Used] = []
    public var unnamed: [Part] = []

    @MainActor public init(lap: Int, editions metas: [EditionMeta], document: SheetDocument) {
        self.lap = lap
        let state = document.session.state
        for o in state.objects where (o.lap ?? 1) == lap {
            switch o.objectKind {
            case .pick: picks += 1
            case .qa: questions += 1
            case .concl: conclusions += 1
            default: break
            }
        }
        let marked = Set(state.strokes.filter { $0.tags.contains("akapen") }.compactMap { state.effectiveAnchor(ofStroke: $0.sid)?.rid })
        let nominated = state.nominations.filter { !$0.isWithdrawn }.map(\.nomination)
        for region in state.regions {
            // 今使われている版だけを見る。やめた版の型を、使われたとは数えない。
            guard let eid = region.currentEdition, let meta = metas.first(where: { $0.eid == eid }), (meta.lap ?? 1) == lap, let doc = document.resources.docs[eid] else { continue }
            editions += 1
            let isCorrected = marked.contains(region.rid) || meta.reason == .akapen
            for section in doc.sections {
                if let id = section.pattern?.id {
                    if let i = used.firstIndex(where: { $0.id == id }) { used[i].sections += 1; used[i].isCorrected = used[i].isCorrected || isCorrected } else { used.append(.init(id: id, sections: 1, isCorrected: isCorrected)) }
                } else if !isCorrected, !section.blocks.isEmpty {
                    let bids = Set(section.blocks.map(\.bid))
                    // もう型にした節は、勧めない。
                    if nominated.contains(where: { $0.eid == eid && !bids.isDisjoint(with: $0.bids) }) { continue }
                    unnamed.append(.init(rid: region.rid, sid: section.sid, title: Self.title(section, in: region)))
                }
            }
        }
        used.sort { ($1.sections, $0.id) < ($0.sections, $1.id) }
    }

    private static func title(_ s: Section, in region: RSFormat.Region) -> String {
        let chapter = region.title ?? region.rid
        return s.head.map { "\(chapter)　\($0.text)" } ?? chapter
    }
}

extension SheetDocument {
    /// 節のブロックの全部（ふりかえりからの指名、節の清書）。
    public func blocks(ofSection sid: String, in rid: String) -> CircledBlocks? {
        guard let region = composed.regions[rid]?.scene, let eid = region.eid, let section = resources.docs[eid]?.sections.first(where: { $0.sid == sid }) else { return nil }
        let bids = section.blocks.map(\.bid), frames = bids.compactMap { region.block($0)?.frame }
        guard let first = frames.first else { return nil }
        return CircledBlocks(rid: rid, eid: eid, bids: bids, frame: frames.dropFirst().reduce(first) { $0.union($1) })
    }
}
