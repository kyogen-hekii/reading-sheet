import Foundation
import RSFormat

/// 版の印刷層（`print.json`）を引くための索引。
///
/// 組版の中身は RKTypeset のもので、ここは「どのブロックがどの出典か」「何が流れに入っているか」だけを見る。
/// 種類ごとの形は知らず、`bid` を持つ要素を入れ子まで読む順にたどるので、種類が増えても直さなくてよい。
public struct PrintIndex: Equatable, Sendable {
    public struct Block: Equatable, Sendable {
        public var bid: String
        /// 複合ブロックの要素（表の列など）では空のことがある
        public var kind: String
        /// 流れに直接並ぶ、いちばん外側のブロック
        public var root: String
        public var sources: [SourceRef]
        public var lineage: [SourceRef]
        /// 図（`kocr://…/fig/…` か、シートに置いた図オブジェクト）
        public var figure: SourceRef?
        /// `keep` で流れに置いたオブジェクト
        public var kept: UUID?
        /// 自分の文字（SMD のまま。入れ子の要素の分は含まない）
        public var text: String
    }
    public let eid: String
    public let rid: String
    /// 読む順
    public let blocks: [Block]
    /// 節の見出し
    public let headings: [String]
    /// 版が使わなかった拾い
    public let unused: Set<UUID>
    private let positions: [String: Int]

    public init(_ print: JSONValue) {
        eid = print["eid"]?.stringValue ?? ""
        rid = print["rid"]?.stringValue ?? ""
        var blocks: [Block] = [], headings: [String] = []
        for section in print["sections"]?.arrayValue ?? [] {
            if let text = section["head"]?["text"]?.stringValue, !text.isEmpty { headings.append(text) }
            for block in section["blocks"]?.arrayValue ?? [] { Self.walk(block, root: nil, &blocks) }
        }
        self.blocks = blocks
        self.headings = headings
        unused = Set((print["unused"]?.arrayValue ?? []).compactMap { $0.stringValue.flatMap { if case .object(let oid) = SourceRef($0) { oid } else { nil } } })
        positions = Dictionary(blocks.enumerated().map { ($1.bid, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// 文字の入る項目。ほかの項目（種類・大きさ・記号など）は、文脈にも検索にも要らない。
    private static let textKeys: Set<String> = [
        "text", "smd", "problem_smd", "cond_smd", "result_smd", "caption", "caption_smd", "bracket_smd", "label_smd", "label", "head", "tex", "cells",
    ]

    private static func walk(_ value: JSONValue, root: String?, _ out: inout [Block]) {
        guard let object = value.objectValue else { return }
        var root = root, at: Int?
        if let bid = object["bid"]?.stringValue {
            root = root ?? bid
            func refs(_ key: String) -> [SourceRef] { (object[key]?.arrayValue ?? []).compactMap { $0.stringValue.map { SourceRef($0) } } }
            let kind = object["k"]?.stringValue ?? "", ref = object["ref"]?.stringValue.map { SourceRef($0) }
            var kept: UUID?
            if kind == "keep", case .object(let oid)? = ref { kept = oid }
            at = out.count
            out.append(
                Block(
                    bid: bid, kind: kind, root: root!, sources: refs("src"), lineage: refs("lineage"),
                    figure: kind == "fig" ? ref : object["fig"]?.stringValue.map { SourceRef($0) }, kept: kept, text: ""))
        }
        var texts: [String] = []
        for member in object.members {
            switch member.value {
            case .string(let text) where textKeys.contains(member.key) && !text.isEmpty: texts.append(text)
            case .array(let items):
                if textKeys.contains(member.key) { texts += items.compactMap(\.stringValue).filter { !$0.isEmpty } }
                for item in items { walk(item, root: root, &out) }
            case .object: walk(member.value, root: root, &out)
            default: break
            }
        }
        if let at { out[at].text = texts.joined(separator: " ") }
    }

    public func block(_ bid: String) -> Block? { positions[bid].map { blocks[$0] } }

    /// 流れに `keep` で置いてあるオブジェクト。
    public var kept: Set<UUID> { Set(blocks.compactMap(\.kept)) }

    /// 入れ子の要素の分も含めた、いちばん外側のブロックの文字。
    public func text(ofRoot root: String) -> String {
        blocks.filter { $0.root == root && !$0.text.isEmpty }.map(\.text).joined(separator: "\n")
    }

    /// 前後の、いちばん外側のブロック（`count` 個ずつ）。
    public func neighbors(of bid: String, count: Int) -> (before: [String], after: [String]) {
        guard let root = block(bid)?.root else { return ([], []) }
        let roots = blocks.filter { $0.root == $0.bid }.map(\.bid)
        guard let i = roots.firstIndex(of: root) else { return ([], []) }
        return (Array(roots[max(0, i - count)..<i]), Array(roots[(i + 1)..<min(roots.count, i + 1 + count)]))
    }

    /// その出典を載せているブロック。図そのものを先に、無ければ出典に挙げているものを探す。
    /// - Parameter objects: 図オブジェクトの出典（`obj:…` で置いた図を、本の図として見つけるため）
    public func block(showing ref: SourceRef, objects: (UUID) -> SourceRef?) -> Block? {
        if case .printed(_, _, let bid, _) = ref { return block(bid) }
        let found = blocks.first { b in
            guard let figure = b.figure else { return false }
            if figure == ref { return true }
            if case .object(let oid) = figure { return objects(oid) == ref }
            return false
        }
        if let found { return found }
        if case .object(let oid) = ref, let kept = blocks.first(where: { $0.kept == oid }) { return kept }
        return blocks.first { $0.sources.contains(ref) } ?? blocks.first { $0.lineage.contains(ref) }
    }
}
