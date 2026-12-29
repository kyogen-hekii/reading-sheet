import Foundation
import RKTypeset
import RSLLM
import enum RSFormat.JSONValue

// 赤ペン（校正）の解釈（DESIGN.md §6.7・§7.8）。
//
// 印の形の判定と文字の読み取りは画面の側で済ませ、ここには分類の済んだ印を渡す。
// 流れ: `Bible.akapenJob` → `AkapenPreview`（確度の低い解釈に答える）→ `Bible.adopt`。

/// 端末で分類した赤ペンの印 1 つ。
public struct AkapenMark: Codable, Equatable, Sendable {
    /// この 1 回の中での番号（`m1`、`m2`…）
    public var id: String
    /// 印の辞書の id。分類できなければ nil
    public var mark: String?
    /// 指しているブロックか要素（当たり判定の結果）
    public var bids: [String]
    /// 読み取った文字
    public var text: String?
    /// リージョンの中での位置
    public var bbox: Rect
    /// 印を作っているストローク
    public var sids: [String]
    public init(id: String, mark: String?, bids: [String], text: String? = nil, bbox: Rect, sids: [String]) {
        self.id = id; self.mark = mark; self.bids = bids; self.text = text; self.bbox = bbox; self.sids = sids
    }

    /// 印が指すブロックを決める。囲みと重なるいちばん内側のものを選び、余白の印なら横に並ぶものを選ぶ。
    /// - Parameter rect: 印刷の流れの左上を原点とする位置
    public static func targets(_ rect: Rect, in layout: RegionLayout) -> [String] {
        targets(rect, in: layout.blocks.map { ($0.bid, $0.parent, $0.frame) })
    }
    /// 同じことを、画面に組んだブロックから決める。
    public static func targets(_ rect: Rect, in blocks: [(bid: String, parent: String?, frame: Rect)]) -> [String] {
        let parents = Set(blocks.compactMap(\.parent)), leaves = blocks.filter { !parents.contains($0.bid) }
        func overlap(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double { max(0, min(b, d) - max(a, c)) }
        // 下線は行の少し下に引かれるので、上に 6pt 広げて見る
        let r = Rect(rect.x, rect.y - 6, rect.w, rect.h + 6)
        let covered = leaves.filter { b in
            let area = overlap(r.x, r.maxX, b.frame.x, b.frame.maxX) * overlap(r.y, r.maxY, b.frame.y, b.frame.maxY)
            return area > 0 && area >= 0.3 * min(r.w * r.h, b.frame.w * b.frame.h)
        }
        if !covered.isEmpty { return covered.map(\.bid) }
        let beside = leaves.max { overlap(r.y, r.maxY, $0.frame.y, $0.frame.maxY) < overlap(r.y, r.maxY, $1.frame.y, $1.frame.maxY) }
        guard let beside, overlap(r.y, r.maxY, beside.frame.y, beside.frame.maxY) > 0 else { return [] }
        return [beside.bid]
    }
}

public struct AkapenInput: Sendable {
    /// 今の版
    public var doc: PrintDoc
    public var marks: [AkapenMark]
    /// 赤ペンを重ねて描いた PNG
    public var image: Data
    /// 声のメモ
    public var voice: String?
    public var sheetID: String, bookID: String, lap: Int, lapKind: String
    /// 検証で照らすもの。章の本文（引用の確かめに使う）と、残さなければならないもの。
    /// 今の版にもうある参照は、入っていなくても通す
    public var refs: ValidationRefs
    public init(doc: PrintDoc, marks: [AkapenMark], image: Data, voice: String? = nil, sheetID: String, bookID: String, lap: Int, lapKind: String, refs: ValidationRefs = ValidationRefs()) {
        self.doc = doc; self.marks = marks; self.image = image; self.voice = voice
        self.sheetID = sheetID; self.bookID = bookID; self.lap = lap; self.lapKind = lapKind; self.refs = refs
    }
}

/// 印 1 つの解釈。
public struct AkapenInterpretation: Codable, Equatable, Sendable {
    public var markId: String
    public var `as`: AkapenFix
    public var target: String?
    public var confidence: Double
    public var question: String?
}

/// ジョブが返した提案。承認されるまでは何も変えない。
public struct ProposalDraft: Codable, Equatable, Sendable {
    public var target: Proposal.Target, id: String, change: Proposal.Change, reason: String, evidence: [String]
}

/// `rs-akapen-wire/1`
struct AkapenWire: Codable, Equatable, Sendable {
    var interpretations: [AkapenInterpretation], patch: [AkapenOp], proposals: [ProposalDraft]

    static let schema: JSONValue = {
        var s = WireSchema.object([
            "interpretations": WireSchema.array(WireSchema.object([
                "mark_id": WireSchema.string, "as": WireSchema.choice(AkapenFix.allCases.map(\.rawValue)), "target": WireSchema.nullableString,
                "confidence": WireSchema.number, "question": WireSchema.nullableString,
            ])),
            "patch": WireSchema.array(["$ref": "#/$defs/op"]),
            "proposals": WireSchema.array(WireSchema.object([
                "target": WireSchema.choice(Proposal.Target.allCases.map(\.rawValue)), "id": WireSchema.string,
                "change": WireSchema.object([
                    "field": WireSchema.choice(Proposal.Change.Field.proposable.map(\.rawValue)), "texts": WireSchema.array(WireSchema.string),
                    "patch": WireSchema.array(["$ref": "#/$defs/op"]),
                ]),
                "reason": WireSchema.string, "evidence": WireSchema.array(WireSchema.string),
            ])),
        ]).objectValue!
        s["$defs"] = [
            "block": WireSchema.block,
            "op": WireSchema.object([
                "op": WireSchema.choice(AkapenOp.Kind.allCases.map(\.rawValue)), "bid": WireSchema.nullableString, "after": WireSchema.nullableString,
                "blocks": WireSchema.array(["$ref": "#/$defs/block"]), "mark_ids": WireSchema.array(WireSchema.string),
            ]),
        ]
        return .object(s)
    }()
}

/// 採用する前の、直した版（§7.8 の手順 4）。
public struct AkapenPreview: Sendable {
    public let caseID: String
    public let input: AkapenInput
    public let interpretations: [AkapenInterpretation]
    public let ops: [AkapenOp]
    /// 条件を満たした提案だけ
    public let proposals: [ProposalDraft]
    /// 落とした提案の理由など
    public let notes: [String]
    public let exchange: Exchange
    /// 確度の低い解釈への答え。印の id → はい／いいえ
    public private(set) var answers: [String: Bool] = [:]

    init(caseID: String, input: AkapenInput, wire: AkapenWire, notes: [String], exchange: Exchange) {
        self.caseID = caseID; self.input = input; interpretations = wire.interpretations; ops = wire.patch; proposals = wire.proposals
        self.notes = notes; self.exchange = exchange
    }

    /// これより低い確度の解釈は、はい・いいえで確かめる
    public static let sureConfidence = 0.6
    /// まだ答えていない、確度の低い解釈
    public var questions: [AkapenInterpretation] { interpretations.filter { $0.confidence < Self.sureConfidence && answers[$0.markId] == nil } }

    /// 解釈が合っているかを答える。確度の高い解釈も取り消せる。
    public mutating func answer(_ markID: String, _ isRight: Bool) { answers[markID] = isRight }

    func isRejected(_ markID: String) -> Bool { answers[markID] == false }
    /// 当てる差分。「いいえ」の印だけから出た直しは外す
    var liveOps: [AkapenOp] { ops.filter { $0.markIds.isEmpty || !$0.markIds.allSatisfy(isRejected) } }

    /// 直した版。答えを変えるたびに作り直せる。
    /// - Parameter eid: 新しい版の ID。前の版と同じ `bid` を引き継ぐので、手書きはそのまま付け替わる
    public func document(eid: String) throws -> PrintDoc {
        let (doc, issues) = try Self.apply(liveOps, to: input, eid: eid)
        if issues.hasErrors { throw BibleError.invalid(issues) }
        return doc
    }

    /// 差分を当てて検証する。
    static func apply(_ ops: [AkapenOp], to input: AkapenInput, eid: String) throws -> (PrintDoc, [Issue]) {
        let old = input.doc
        var base = flatten(old)
        for i in base.blocks.indices {
            // 系譜の bid は「1 つ前の版」を指す。今の版から見た前の前の版の分は落とす（bid が同じなら、それが対応になる）
            base.blocks[i].lineage.removeAll { !$0.contains(":") }
        }
        let revs = Dictionary(old.sections.compactMap { $0.pattern.map { ($0.id, $0.rev) } }, uniquingKeysWith: { a, _ in a })
        let new = try unflatten(try base.patched(ops), eid: eid, rid: old.rid, chapterID: old.chapterID, patternRevs: revs)

        var refs = input.refs
        refs.patterns = revs
        refs.previousBids = Set(old.nodes.map(\.meta.bid))
        func known(_ ref: String) {
            if ref.hasPrefix("kocr://") { refs.bookURIs.insert(ref) } else if ref.hasPrefix("pick:") { refs.picks.insert(String(ref.dropFirst(5))) } else if let c = ref.firstIndex(of: ":") {
                refs.objects.insert(String(ref[ref.index(after: c)...]))
            }
        }
        for b in flatten(old).blocks {
            (b.src + b.lineage).forEach(known)
            for a in b.attrs where ["fig", "ref", "to"].contains(a.key) { known(a.value) }
        }
        old.unused.forEach(known)
        // 前の版にもうあった問題（章の本文が手元に無くて引用を確かめられないなど）は、この直しのせいではない
        let before = validate(old, refs: refs)
        return (new, validate(new, refs: refs).filter { !before.contains($0) })
    }
}

extension AkapenInput {
    /// 印の付いた所の、型とブロックの種類。直しの数え上げに使う。
    func place(_ bid: String?) -> (kind: String, sid: String, pattern: PatternRef?)? {
        guard let bid else { return nil }
        if let s = doc.sections.first(where: { $0.sid == bid }) { return ("h", s.sid, s.pattern) }
        guard let n = doc.nodes.first(where: { $0.meta.bid == bid }) else { return nil }
        return (n.kind, n.sid, doc.sections.first { $0.sid == n.sid }?.pattern)
    }
}
