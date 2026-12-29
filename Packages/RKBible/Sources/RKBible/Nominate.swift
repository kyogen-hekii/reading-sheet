import Foundation
import RKTypeset

/// 「型にする」で囲んだ部分（§7.5）。
public struct Selection: Sendable {
    public var doc: PrintDoc
    /// 囲みに 70% 以上入ったブロックか要素。
    public var bids: [String]
    public var sids: [String], oids: [String]
    public var bbox: Rect
    public init(doc: PrintDoc, bids: [String], sids: [String] = [], oids: [String] = [], bbox: Rect) {
        self.doc = doc; self.bids = bids; self.sids = sids; self.oids = oids; self.bbox = bbox
    }
}

/// 出所の記録に要るもの。時刻と ID は呼ぶ側が決める（この関数は時計も乱数も使わない）。
public struct NominationMeta: Sendable {
    public var patternID: String
    public var bookID: String, bookTitle: String, chapterTitle: String, sheetID: String
    public var lap: Int, lapKind: String, bookTypes: [String]
    public var at: String, device: String
    /// 書かなければ「〈章名〉の〈ブロックの種類〉」。
    public var name: String?
    /// 「どこが良かったか」。
    public var goodPoint: String?
    public init(patternID: String, bookID: String, bookTitle: String, chapterTitle: String, sheetID: String, lap: Int, lapKind: String,
                bookTypes: [String] = [], at: String, device: String, name: String? = nil, goodPoint: String? = nil) {
        self.patternID = patternID; self.bookID = bookID; self.bookTitle = bookTitle; self.chapterTitle = chapterTitle; self.sheetID = sheetID
        self.lap = lap; self.lapKind = lapKind; self.bookTypes = bookTypes; self.at = at; self.device = device; self.name = name; self.goodPoint = goodPoint
    }
}

/// op `pat.nominate` のペイロード（§4.5）。
public struct NominateOp: Codable, Equatable, Sendable {
    public var op = "pat.nominate"
    public var patternId: String, rev: Int, rid: String, eid: String
    public var bids: [String], sids: [String], oids: [String], bbox: Rect
}

public struct Nomination: Equatable, Sendable { public var entry: PatternCollection.Entry, op: NominateOp }

/// シートの部分を型に昇格させる（`RKBible.nominate`）。LLM を使わずに作れる分だけで、名前などの整えは後から（`tidy: pending`）。
public func nominate(_ sel: Selection, _ meta: NominationMeta) throws -> Nomination {
    let picked = Set(sel.bids)
    var blocks: [Block] = [], focus: [String] = [], total = 0
    for s in sel.doc.sections {
        total += s.blocks.count
        for b in s.blocks {
            var inside: [String] = []
            b.walk(sid: s.sid) { if picked.contains($0.meta.bid) { inside.append($0.meta.bid) } }
            guard !inside.isEmpty else { continue }
            // 複合ブロックの一部だけなら、ブロック全体を対象にして、囲んだ部分を focus に残す
            blocks.append(b)
            if !inside.contains(b.bid) { focus += inside }
        }
    }
    guard !blocks.isEmpty else { throw Issue("nominate.empty", "囲んだ部分に、印刷層のブロックが無い") }

    let level: Pattern.Level = blocks.count == total && total > 1 ? .region : blocks.count == 1 ? .block : .section
    var kinds: [String] = []
    for b in blocks { let n = kindNames[b.k] ?? b.k; if !kinds.contains(n) { kinds.append(n) } }
    let bids = blocks.map(\.bid)
    let pattern = Pattern(
        format: Pattern.formatID, id: meta.patternID, name: meta.name ?? "\(meta.chapterTitle)の\(kinds.prefix(3).joined(separator: "・"))",
        level: level, rev: 1, status: .active,
        origin: .sheet(.init(bookId: meta.bookID, bookTitle: meta.bookTitle, sheetId: meta.sheetID, lap: meta.lap, lapKind: meta.lapKind,
                             rid: sel.doc.rid, eid: sel.doc.eid, bids: bids, sids: sel.sids, oids: sel.oids, focus: focus.isEmpty ? nil : focus, bbox: sel.bbox,
                             uri: "rs://sheet/\(meta.sheetID)/r/\(sel.doc.rid)/b/\(bids[0])?e=\(sel.doc.eid)", nominatedAt: meta.at, nominatedBy: meta.device)),
        description: blocks.map { kindNames[$0.k] ?? $0.k }.joined(separator: " → "), elements: elements(of: blocks),
        skeleton: "skeleton.json", example: "example.png",
        when: .init(bookTypes: meta.bookTypes, lapKinds: [meta.lapKind]), stats: .init(),
        // 型を当てた部分から生まれたら、その型が親（系譜）
        parents: sel.doc.sections.filter { s in s.blocks.contains { bids.contains($0.bid) } }.compactMap(\.pattern?.id).reduce(into: []) { if !$0.contains($1) { $0.append($1) } },
        supersededBy: nil, tidy: .pending,
        changelog: [.init(rev: 1, at: meta.at, by: "user", reason: meta.goodPoint.map { "シートから指名: \($0)" } ?? "シートから指名")])
    return Nomination(entry: .init(pattern: pattern, skeleton: Skeleton(from: blocks)),
                      op: NominateOp(patternId: meta.patternID, rev: 1, rid: sel.doc.rid, eid: sel.doc.eid, bids: bids, sids: sel.sids, oids: sel.oids, bbox: sel.bbox))
}

private let kindNames = ["title": "題", "h": "見出し", "p": "段落", "lead": "論理行", "formula": "式", "fig": "図", "figtable": "図の比較表", "cases": "場合分け",
                         "strip": "連続図", "pair": "2 図の対照", "linked": "つないだ図", "callout": "注記", "ref": "参考", "steps": "手順", "example": "例題",
                         "list": "箇条", "space": "余白", "keep": "残したカード", "figslot": "図の空枠", "link": "参照"]
