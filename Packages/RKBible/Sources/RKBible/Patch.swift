import RKTypeset
import RSLLM

/// 版や骨格への差分 1 つ（`rs-akapen-wire/1` の `patch[]`）。
public struct AkapenOp: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case set, replace, insert, delete, move }
    public var op: Kind
    /// 直す相手（ブロックか要素の bid、または節の sid）。`insert` では使わない
    public var bid: String?
    /// `insert` と `move` の行き先。このブロックの直後に入る。節の sid なら、その節の先頭
    public var after: String?
    public var blocks: [WireBlock]
    /// この直しのもとになった印。「いいえ」と答えた印の直しを外すために使う
    public var markIds: [String]
    public init(_ op: Kind, bid: String? = nil, after: String? = nil, blocks: [WireBlock] = [], markIds: [String] = []) {
        self.op = op; self.bid = bid; self.after = after; self.blocks = blocks; self.markIds = markIds
    }
}

extension WireDoc {
    /// 差分を順に当てる。当てられなければ、理由の一覧を投げる。形の検査は、この後の `unflatten` が行う。
    func patched(_ ops: [AkapenOp]) throws -> WireDoc {
        var out = self, issues: [String] = []
        for (n, op) in ops.enumerated() {
            if let problem = out.apply(op) { issues.append("patch[\(n)]（\(op.op.rawValue)）: \(problem)") }
        }
        guard issues.isEmpty else { throw JobFailure(issues: issues) }
        out.renumberSlots()
        return out
    }

    /// `bid` と、その中のブロック・要素の範囲。平坦な形では親のすぐ後に子が続く。
    private func subtree(_ bid: String) -> Range<Int>? {
        guard let start = blocks.firstIndex(where: { $0.bid == bid }) else { return nil }
        var inside: Set<String> = [bid], end = start + 1
        while end < blocks.count, let p = blocks[end].parent, inside.contains(p) {
            inside.insert(blocks[end].bid)
            end += 1
        }
        return start..<end
    }

    private mutating func apply(_ op: AkapenOp) -> String? {
        switch op.op {
        case .set:
            guard let bid = op.bid, op.blocks.count == 1 else { return "bid と、blocks が 1 つ要る" }
            let new = op.blocks[0]
            if let s = sections.firstIndex(where: { $0.sid == bid }) {
                guard new.k == "h" else { return "節の見出しは k を h にして書く" }
                func attr(_ key: String) -> String? { new.attrs.first { $0.key == key }?.value }
                sections[s].headText = new.smd
                sections[s].headNum = attr("num")
                sections[s].headNumStyle = attr("num_style")
                return nil
            }
            guard let i = blocks.firstIndex(where: { $0.bid == bid }) else { return "\(bid) が無い" }
            guard new.k == blocks[i].k else { return "種類は変えられない（\(blocks[i].k) → \(new.k)）。replace を使う" }
            blocks[i].smd = new.smd
            blocks[i].attrs = new.attrs
            blocks[i].src = new.src
        case .replace:
            guard let bid = op.bid, let range = subtree(bid) else { return "\(op.bid ?? "bid") が無い" }
            guard !op.blocks.isEmpty else { return "blocks が空。消すなら delete を使う" }
            let old = blocks[range.lowerBound]
            blocks.replaceSubrange(range, with: placed(op.blocks, sid: old.sid, parent: old.parent, slot: old.slot, from: bid))
        case .insert:
            guard !op.blocks.isEmpty else { return "blocks が空" }
            return insert(op.blocks, after: op.after)
        case .delete:
            guard let bid = op.bid else { return "bid が要る" }
            if sections.contains(where: { $0.sid == bid }) {
                sections.removeAll { $0.sid == bid }
                blocks.removeAll { $0.sid == bid }
            } else if let range = subtree(bid) { blocks.removeSubrange(range) } else { return "\(bid) が無い" }
        case .move:
            guard let bid = op.bid, let range = subtree(bid) else { return "\(op.bid ?? "bid") が無い" }
            var taken = Array(blocks[range])
            guard let after = op.after, !taken.contains(where: { $0.bid == after }) else { return "after に、動かすものの外のブロックが要る" }
            let backup = blocks
            blocks.removeSubrange(range)
            taken[0].parent = nil
            taken[0].slot = nil
            if let problem = insert(taken, after: after) {
                blocks = backup
                return problem
            }
        }
        return nil
    }

    private mutating func insert(_ new: [WireBlock], after: String?) -> String? {
        guard let after else { return "after が要る" }
        if sections.contains(where: { $0.sid == after }) {
            // 空の節なら末尾に置く。節をまたぐ並びは unflatten が見ない
            let at = blocks.firstIndex { $0.sid == after } ?? blocks.count
            blocks.insert(contentsOf: placed(new, sid: after, parent: nil, slot: nil), at: at)
            return nil
        }
        guard let range = subtree(after) else { return "after の \(after) が無い" }
        let anchor = blocks[range.lowerBound]
        // 親に after を書いてあれば、その中の先頭に入れる
        if new[0].parent == after, let slot = new[0].slot {
            blocks.insert(contentsOf: placed(new, sid: anchor.sid, parent: after, slot: slot), at: range.lowerBound + 1)
        } else {
            blocks.insert(contentsOf: placed(new, sid: anchor.sid, parent: anchor.parent, slot: anchor.slot), at: range.upperBound)
        }
        return nil
    }

    /// 入れるブロックの、いちばん外側のものを行き先の親と slot に合わせる。
    /// - Parameter from: 置き換えられる bid。引き継ぐブロックが無ければ、先頭のブロックの系譜に書く（手書きの付け替えに要る）
    private func placed(_ new: [WireBlock], sid: String, parent: String?, slot: String?, from: String? = nil) -> [WireBlock] {
        let ids = Set(new.map(\.bid))
        var out = new
        for i in out.indices {
            out[i].sid = sid
            if out[i].parent.map({ !ids.contains($0) }) ?? true {
                out[i].parent = parent
                out[i].slot = slot
            }
        }
        if let from, !ids.contains(from), !out.contains(where: { $0.lineage.contains(from) }) { out[0].lineage.append(from) }
        return out
    }

    /// `items.0`・`items.1`… の番号を、並びの順に振り直す。
    private mutating func renumberSlots() {
        var counts: [String: Int] = [:]
        for i in blocks.indices {
            guard let parent = blocks[i].parent, let slot = blocks[i].slot, let dot = slot.firstIndex(of: ".") else { continue }
            let key = parent + "/" + slot[..<dot]
            blocks[i].slot = "\(slot[..<dot]).\(counts[key, default: 0])"
            counts[key, default: 0] += 1
        }
    }
}
