import Foundation
import RKBible
import RKTypeset
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// 版の採用と復元（§7.7）。1 つの undo グループに入れる op を作り、不変条件を確かめる。
public struct EditionAdoption: Sendable {
    public var bodies: [OpBody]
    /// 付け替えで動く手書きの数
    public var moved: Int
    /// 余白置き場に行くストロークとオブジェクト
    public var orphans: [UUID]
    /// 採用した後の見え方（プレビュー）
    public var preview: ComposedRegion

    public enum Failure: Error, Equatable, Sendable {
        case missingEdition(String)
        case unknownRegion(String)
        /// 採用の前後で数が変わる、または付き先の無いものがある
        case broken(String)
    }

    /// - Parameters:
    ///   - doc: 採用する版の中身。`resources.docs` に無くてもよい
    ///   - extra: 採用と一緒に書く op（赤ペンを反映済みにするなど）
    public static func plan(rid: String, doc: PrintDoc, state: SheetState, resources: ComposerResources, composer: SheetComposer, extra: [OpBody] = []) throws(Failure) -> EditionAdoption {
        guard let region = state.region(rid) else { throw .unknownRegion(rid) }
        var resources = resources
        resources.docs[doc.eid] = doc
        if let old = region.currentEdition, resources.docs[old] == nil { throw .missingEdition(old) }

        // 試しに採用した状態を作り、合成にかける。付け替えは合成の中で済むので、ここで別の規則を持たない。
        var author = OpAuthor(clock: HLC(device: "preview-00000000", last: state.latestHLC))
        func trying(_ bodies: [OpBody]) -> SheetState {
            var s = state
            s.merge(bodies.map { author.op($0) })
            return s
        }
        var bodies: [OpBody] = [.edAdopt(rid: rid, eid: doc.eid, prev: region.currentEdition)]
        bodies += extra + useMaterials(rid: rid, doc: doc, state: state)
        var after = trying(bodies)
        bodies += cards(rid: rid, doc: doc, before: state, after: after, resources: resources, composer: composer)
        after = trying(bodies)
        let first = composer.compose(after, resources, only: nil)
        guard let composed = first.region(rid) else { throw .unknownRegion(rid) }
        bodies += composed.derived
        after = trying(bodies)
        guard let preview = composer.compose(after, resources).region(rid) else { throw .unknownRegion(rid) }

        // 不変条件
        guard after.strokeIDs == state.strokeIDs else { throw .broken("手書きの数が変わる") }
        guard Set(after.objects.map(\.oid)) == Set(state.objects.map(\.oid)) else { throw .broken("オブジェクトの数が変わる") }
        let lost = preview.strokes.filter { $0.anchor == nil }
        guard lost.isEmpty else { throw .broken("付き先の無い手書きが \(lost.count) 本ある") }
        guard preview.derived.isEmpty else { throw .broken("付け替えが 1 回で終わらない") }

        var moved = 0, orphans: [UUID] = []
        for body in composed.derived {
            switch body {
            case .inkAnchor(let items):
                moved += items.count
                orphans += items.filter { isMargin($0.anchor) }.map(\.sid)
            case .objSet(let oid, let set):
                if let a = set["anchor"].flatMap({ try? RSFormat.Anchor(json: $0) }), isMargin(a) { orphans.append(oid) }
            default: break
            }
        }
        return EditionAdoption(bodies: bodies, moved: moved, orphans: orphans, preview: preview)
    }

    private static func isMargin(_ a: RSFormat.Anchor) -> Bool { if case .region(_, .margin?, _, _, _) = a.target { true } else { false } }

    /// 版に使われた拾いと、織り込まれた問答・結論に印を付ける（§7.7 の 5 と 6）。
    private static func useMaterials(rid: String, doc: PrintDoc, state: SheetState) -> [OpBody] {
        let woven = doc.wovenObjects
        guard !woven.isEmpty else { return [] }
        // 手書きの付いたカードは隠さない。
        let written = Set(state.strokes.compactMap { s -> UUID? in
            if case .object(let oid, _, _, _)? = state.effectiveAnchor(ofStroke: s.sid).flatMap(target) { oid } else { nil }
        })
        return state.objects.compactMap { o in
            guard let bid = woven[o.oid], state.effectiveAnchor(ofObject: o.oid)?.rid == rid else { return nil }
            let mark = RSFormat.JSONValue.object(["eid": .string(doc.eid), "bid": .string(bid)])
            switch o.objectKind {
            case .pick where o.text("state") != "woven": return .objSet(oid: o.oid, set: ["props.state": "woven", "props.woven_into": mark])
            case .qa where o.text("vis") != "woven" && !written.contains(o.oid) && o.prop("locked")?.boolValue != true:
                return .objSet(oid: o.oid, set: ["props.vis": "woven", "props.woven_into": mark])
            case .concl where o.text("state") != "woven" && !written.contains(o.oid):
                return .objSet(oid: o.oid, set: ["props.state": "woven", "props.woven_into": mark])
            default: return nil
            }
        }
    }
    private static func target(_ e: EffectiveAnchor) -> RSFormat.Anchor.Target? {
        switch e { case .use(let a, _), .reanchor(let a, _, _): a.target; case .margin: nil }
    }

    /// 前の版の流れに差し込んであったカードのうち、新しい版が `keep` で残さなかったものを、対象の新しい行き先の直後に差し込む。
    private static func cards(
        rid: String, doc: PrintDoc, before: SheetState, after: SheetState, resources: ComposerResources, composer: SheetComposer
    ) -> [OpBody] {
        let kept = doc.keptObjects, present = Set(after.inserts(in: rid).compactMap(\.ref))
        let old = before.currentEdition(of: rid).flatMap { resources.docs[$0] }
        var out: [OpBody] = []
        for insert in before.inserts(in: rid) {
            guard let ref = insert.ref, !kept.contains(ref), !present.contains(ref), let object = after.object(ref),
                  object.text("vis") != "woven", object.text("vis") != "hidden", object.text("state") != "woven" else { continue }
            let target = insert.after.flatMap { bid in old.flatMap { doc.successor(of: bid, in: $0) } }.flatMap(doc.outermost) ?? doc.lastBlockID
            out.append(.edInsert(EditionInsert(rid: rid, eid: doc.eid, iid: "ins-" + RSID.random(6), after: target, kind: insert.kind, ref: ref, height: insert.height)))
        }
        return out
    }
}

/// 赤ペンの版を採用したら、その元になった赤ペンを反映済みにして隠す（§7.8 の 5。消さない）。
public enum AkapenMarks {
    /// まだ反映していない赤ペンを、書いたまとまりごとに分ける。上から順に m1、m2…。
    ///
    /// 続けて近くに書いた線（2 秒・24pt。§7.7 の 3）は 1 つの印にする。
    public static func pending(in region: ComposedRegion) -> [AkapenPage.Mark] {
        struct Group { var sids: [UUID], frame: Rect2D, last: Int64 }
        var groups: [Group] = []
        let strokes = region.strokes.filter { $0.tags.contains("akapen") && !$0.isHidden }.sorted { $0.createdAt < $1.createdAt }
        for s in strokes {
            if let last = groups.last, Double(s.createdAt.wallMS - last.last) <= Grouping.seconds * 1000, s.bounds.distance(to: last.frame) <= Grouping.distance {
                groups[groups.count - 1].sids.append(s.sid)
                groups[groups.count - 1].frame = last.frame.union(s.bounds)
                groups[groups.count - 1].last = s.createdAt.wallMS
            } else { groups.append(Group(sids: [s.sid], frame: s.bounds, last: s.createdAt.wallMS)) }
        }
        let blocks = region.scene.blocks.map { (bid: $0.bid, parent: $0.parent, frame: Rect($0.frame.x, $0.frame.y, $0.frame.width, $0.frame.height)) }
        return groups.sorted { ($0.frame.y, $0.frame.x) < ($1.frame.y, $1.frame.x) }.enumerated().map { n, g in
            let f = g.frame
            return .init(id: "m\(n + 1)", sids: g.sids, bids: AkapenMark.targets(Rect(f.x, f.y, f.width, f.height), in: blocks), frame: f)
        }
    }

    static func done(_ meta: EditionMeta, _ state: SheetState) -> [OpBody] {
        guard meta.reason == .akapen else { return [] }
        let used = meta.details["inputs"]?["marks"]?.arrayValue.map { Set($0.compactMap { $0.stringValue.flatMap(UUID.init(rsString:)) }) }
        let made = SheetFacts.editionTime(meta.eid)
        let sids = state.strokes.filter { s in
            guard s.tags.contains("akapen"), !s.tags.contains("akapen-done"), state.effectiveAnchor(ofStroke: s.sid)?.rid == meta.rid else { return false }
            // 元になった線が書かれていなければ、版ができるより前に書いたもの。後から書いた赤ペンは、まだ反映されていない。
            return used?.contains(s.sid) ?? made.map { s.createdAt < $0 } ?? true
        }.map(\.sid)
        return sids.isEmpty ? [] : [.inkTag(sids: sids, add: ["akapen-done"], remove: [], shape: nil)]
    }
}
