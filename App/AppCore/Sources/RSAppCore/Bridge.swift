import Foundation
import RKTypeset
import RSCanvasCore
import RSFormat

// RSFormat（レーン C）と RKTypeset（レーン B）には、同じ意味の型が別々にある（NOTES-lane-b §4）。
// ここ以外では混ぜない。どちらかに寄せたら、このファイルは要らなくなる。

extension RSFormat.Anchor {
    /// 組版の側のアンカーから。
    init(_ a: RKTypeset.Anchor) throws { try self.init(json: JSONValue(parsing: RSJSON.encode(a))) }
    /// 組版の側のアンカーへ。知らない種類なら nil。
    var typeset: RKTypeset.Anchor? {
        guard let data = try? json.serialized() else { return nil }
        return try? RSJSON.decode(RKTypeset.Anchor.self, data)
    }
}

extension PrintDoc {
    public init(json: RSFormat.JSONValue) throws { self = try RSJSON.decode(PrintDoc.self, json.serialized()) }
    public func json() throws -> RSFormat.JSONValue { try JSONValue(parsing: RSJSON.encode(self)) }

    /// LLM に渡す用。画像実体の固定はアプリ内部の情報なので、出典の URI へ戻す。
    public func unpinningFigures() throws -> PrintDoc {
        func clean(_ value: RSFormat.JSONValue) -> RSFormat.JSONValue {
            switch value {
            case .string(let text) where text.hasPrefix("kocr://"): return .string(FigureRef.unpin(text))
            case .array(let items): return .array(items.map(clean))
            case .object(let object):
                var out = JSONObject()
                for member in object.members { out[member.key] = clean(member.value) }
                return .object(out)
            default: return value
            }
        }
        return try PrintDoc(json: clean(json()))
    }
}

extension Rect2D {
    init(_ r: Rect) { self.init(r.x, r.y, r.w, r.h) }
}
extension Point2D {
    init(_ p: Point) { self.init(p.x, p.y) }
}

extension EditionInsert {
    func typeset(order: Int) -> RKTypeset.Insert? {
        let kind = RKTypeset.Insert.Kind(rawValue: kind) ?? .obj
        // `SheetState.inserts` は書いた順に並んでいる。その順番を、同じ場所の中での並びに使う。
        return RKTypeset.Insert(iid: iid, after: after, kind: kind, ref: ref.map { "obj:" + $0.rsString }, h: height, hlc: String(format: "%08d", order))
    }
}

extension RKTypeset.Override {
    init(bid: String, _ o: JSONObject) {
        self.init(bid: bid, size: o["size"]?.stringValue.flatMap(FigSize.init), side: o["side"]?.stringValue.flatMap(FigSide.init),
                  wrap: o["wrap"]?.boolValue, dy: o["dy"]?.doubleValue, h: o["h"]?.doubleValue)
    }
}

/// `obj:<oid>` の形の参照。
func objectID(_ ref: String?) -> UUID? {
    guard let ref, ref.hasPrefix("obj:") else { return nil }
    return UUID(rsString: String(ref.dropFirst(4)))
}

extension PrintDoc {
    /// 使われた拾い・織り込まれた問答と結論 → 使った先のブロック（`lineage` の `pick:`・`qa:`・`concl:`）。
    var wovenObjects: [UUID: String] {
        var out: [UUID: String] = [:]
        for node in nodes {
            for ref in node.meta.lineage {
                for prefix in ["pick:", "qa:", "concl:"] where ref.hasPrefix(prefix) {
                    if let oid = UUID(rsString: String(ref.dropFirst(prefix.count))), out[oid] == nil { out[oid] = node.meta.bid }
                }
            }
        }
        return out
    }

    /// 流れの中に、そのまま残されたオブジェクト（`keep` と、図として置かれたもの）。
    var keptObjects: Set<UUID> {
        var out: Set<UUID> = []
        for section in sections {
            for block in section.blocks { block.walk(sid: section.sid) { out.formUnion($0.figs.compactMap(objectID)) } }
            for case .keep(let ref) in section.blocks.map(\.content) { if let oid = objectID(ref) { out.insert(oid) } }
        }
        return out
    }

    var lastBlockID: String? { sections.last { !$0.blocks.isEmpty }?.blocks.last?.bid }

    /// 前の版のブロックの行き先。同じ `bid`、系譜、同じ出典の順に探す（§7.7 の 1 と 2）。
    func successor(of bid: String, in old: PrintDoc) -> String? {
        let mine = nodes
        if mine.contains(where: { $0.meta.bid == bid }) { return bid }
        if let n = mine.first(where: { $0.meta.lineage.contains(bid) }) { return n.meta.bid }
        guard let before = old.nodes.first(where: { $0.meta.bid == bid }) else { return nil }
        let sources = Set(before.meta.src + before.figs)
        return mine.first { !sources.isDisjoint(with: $0.meta.src + $0.figs) }?.meta.bid
    }

    /// `ed.insert` の `after` に使えるのは、いちばん外側のブロックだけ。要素なら、その親をたどる。
    func outermost(_ bid: String) -> String? {
        let parents = Dictionary(nodes.map { ($0.meta.bid, $0.parent) }, uniquingKeysWith: { a, _ in a })
        var bid = bid, seen: Set<String> = []
        while let parent = parents[bid] ?? nil, seen.insert(bid).inserted { bid = parent }
        return parents[bid] == nil ? nil : bid
    }
}
