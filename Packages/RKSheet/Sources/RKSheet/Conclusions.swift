import Foundation
import RSFormat
import RSStore

/// 会話の結論（§15.3.3）。文と場所を選ぶのは RSLLM の `conclude` で、ここは置く・動かす・戻す。
public struct ConclusionDraft: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable { case definition, correction, example, relation, open }
    public enum Mode: String, Sendable {
        /// すぐ置く（WS5）
        case provisional
        /// 「置く」「やめる」を付けて薄く出す（WS6）
        case ghost
    }
    public var thread: String
    public var smd: String
    public var kind: Kind
    public var mode: Mode
    /// 候補の中から選ばれた場所。無いか、確度が足りなければ、スレッドのカードの直後に置く
    public var target: SourceRef?
    /// `target` の属するリージョン（`AskContextBuilder.Candidate.rid`）
    public var rid: String?
    public var confidence: Double?
    /// LLM が使えない間に答えの 1 行目を仮に置くときは nil。待ち行列が、後で作り直す
    public var xid: String?
    public init(
        thread: String, smd: String, kind: Kind, mode: Mode = .provisional, target: SourceRef? = nil, rid: String? = nil, confidence: Double? = nil,
        xid: String? = nil
    ) {
        self.thread = thread; self.smd = smd; self.kind = kind; self.mode = mode
        self.target = target; self.rid = rid; self.confidence = confidence; self.xid = xid
    }
}

extension BookSheet {
    /// 結論を置く（操作 `conclusion.place`）。
    ///
    /// 同じスレッドに、ユーザーが手を入れていない結論がもうあれば、置き換える。手を入れたものには触らない。
    /// 同じ `xid` で 2 度呼ばれたら、前に置いたものを返す（運び方は、再起動の後に同じ操作を呼び直す）。
    /// ステップが作った内容は普通の undo の単位になるので（§15.4.6）、undo でも戻せる。置き換えたものも一緒に戻る。
    /// 清書している最中のリージョンには、採用が終わってから呼ぶこと。
    /// - Parameter region: スレッドを区切ったときのリージョン（`ThreadTracker.Closed.rid`）
    @discardableResult
    public func placeConclusion(_ draft: ConclusionDraft, in region: String) throws -> UUID {
        let model = model(), state = model.state
        let same = state.objects.filter { $0.kind == "concl" && $0.props["thread"]?.stringValue == draft.thread }
        if let xid = draft.xid, let placed = same.last(where: { $0.props["xid"]?.stringValue == xid }) { return placed.oid }
        let cards = state.objects.filter { $0.kind == "qa" && $0.props["thread"]?.stringValue == draft.thread }

        let target = (draft.confidence ?? 0) >= SheetModel.enoughConfidence ? draft.target : nil
        let home = draft.rid.flatMap { state.region($0)?.rid } ?? region
        let place = model.placement(
            at: model.conclusionPosition(target: target, confidence: draft.confidence ?? 0, thread: draft.thread, in: target == nil ? region : home),
            geometry: session.manifest.geometry)
        guard state.region(place.rid) != nil else { throw SheetError.unknownRegion(place.rid) }

        var props: JSONObject = [
            "smd": .string(draft.smd), "kind": .string(draft.kind.rawValue), "thread": .string(draft.thread),
            "from": JSONValue(strings: cards.map(\.oid.rsString)), "placed": "auto", "state": .string(draft.mode.rawValue),
        ]
        props.put("target", target.map { .string($0.description) })
        props.put("conf", draft.confidence.map(JSONValue.double))
        props.put("xid", draft.xid.map(JSONValue.string))
        let oid = UUID()
        var ops = same.filter(\.isUntouched).map { OpBody.objDel(oid: $0.oid) }
        ops.append(.objAdd(ObjectAdd(oid: oid, kind: "concl", rid: place.rid, anchor: place.anchor, size: place.size, z: place.z, props: props)))
        ops += [place.insertOp(oid: oid, kind: "concl")].compactMap { $0 }
        try session.perform(ops)
        return oid
    }

    /// トーストの「場所を変える」。ユーザーが選んだ場所なので、確度は見ない。
    public func moveConclusion(_ oid: UUID, to target: SourceRef, in rid: String) throws {
        let model = model(), state = model.state
        guard state.object(oid)?.kind == "concl" else { return }
        guard state.region(rid) != nil else { throw SheetError.unknownRegion(rid) }
        let place = model.placement(at: model.insertPosition(for: [target], in: rid), geometry: session.manifest.geometry)
        let set: JSONObject = [
            "anchor": place.anchor.json, "props.target": .string(target.description), "props.placed": "user", "props.state": "kept",
        ]
        let old = state.regions.flatMap { region in
            state.inserts(in: region.rid).filter { $0.ref == oid }.map { OpBody.edUninsert(rid: region.rid, iid: $0.iid) }
        }
        try session.perform(old + [.objSet(oid: oid, set: set)] + [place.insertOp(oid: oid, kind: "concl")].compactMap { $0 })
    }

    /// 仮置きのままでよい（WS6 の「置く」、文を直したとき）。この後は、アプリが置き換えない。
    public func keepConclusion(_ oid: UUID) throws {
        guard session.withState({ $0.object(oid)?.kind == "concl" }) else { return }
        try session.perform([.objSet(oid: oid, set: ["props.state": "kept"])])
    }

    /// トーストの「戻す」と、WS6 の「やめる」。置いた後にほかのことを書いていても、結論だけを消せる。
    public func removeConclusion(_ oid: UUID) throws {
        guard session.withState({ $0.object(oid)?.kind == "concl" }) else { return }
        try session.perform([.objDel(oid: oid)])
    }
}

extension SheetObject {
    /// アプリが置いたままの結論。
    fileprivate var isUntouched: Bool {
        kind == "concl" && props["placed"] == "auto" && (props["state"] == "provisional" || props["state"] == "ghost")
    }
}
