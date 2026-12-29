import Foundation
import RKTypeset
import enum RSFormat.JSONValue

/// 清書に渡す型を選ぶ条件（§7.6）。
public struct CatalogContext: Sendable {
    public enum Scope: Sendable { case section, region, sheet }
    public var scope: Scope
    public var bookTypes: [String], lapKind: String
    /// ユーザーが固定（ピン）した型。この順で先頭に並べる
    public var pinned: [String]
    public init(scope: Scope, bookTypes: [String], lapKind: String, pinned: [String] = []) {
        self.scope = scope; self.bookTypes = bookTypes; self.lapKind = lapKind; self.pinned = pinned
    }
}

/// 清書のプロンプトに入れる型の一覧。
public struct PatternCatalog: Equatable, Sendable {
    /// 並べた順
    public var patterns: [Pattern]
    /// システムプロンプトに入れる要約（1 行に 1 件の JSON）
    public var text: String
    /// 要約のおおよそのトークン数。日本語はほぼ 1 字 1 トークンなので、字数で多めに見る
    public var roughTokens: Int { text.unicodeScalars.count }
    /// 多すぎるので、どう絞るかをユーザーに聞く（U-17）
    public var needsNarrowing: Bool { roughTokens > Self.maxTokens }
    /// `unflatten` と `validate` に渡す版。一覧に無い型は使えない
    public var revs: [String: Int] { Dictionary(uniqueKeysWithValues: patterns.map { ($0.id, $0.rev) }) }
    public var refs: [PatternRef] { patterns.map { PatternRef(id: $0.id, rev: $0.rev) } }
    /// 見本の画像も送る型（上位 4 件）
    public var withExamples: [Pattern] { Array(patterns.filter { $0.example != nil }.prefix(4)) }

    public static let maxTokens = 20_000
}

public extension PatternCollection {
    /// 条件に合う型を全件、並べて要約する（`RKBible.catalog`）。条件はユーザーが決めたもので、ここで勝手に絞らない。
    func catalog(_ c: CatalogContext) throws -> PatternCatalog {
        let matching = entries.filter { e in
            let p = e.pattern
            return p.status == .active && (c.scope != .section || p.level != .region)
                && (p.when.bookTypes.isEmpty || !Set(p.when.bookTypes).isDisjoint(with: c.bookTypes))
                && (p.when.lapKinds.isEmpty || p.when.lapKinds.contains(c.lapKind))
        }
        let sorted = matching.sorted { a, b in
            let x = c.pinned.firstIndex(of: a.pattern.id) ?? .max, y = c.pinned.firstIndex(of: b.pattern.id) ?? .max
            if x != y { return x < y }
            let r = a.pattern.stats.smoothedRate, s = b.pattern.stats.smoothedRate
            if r != s { return r > s }
            let t = a.pattern.stats.lastUsedAt ?? "", u = b.pattern.stats.lastUsedAt ?? ""
            return t != u ? t > u : a.pattern.id < b.pattern.id
        }
        return PatternCatalog(patterns: sorted.map(\.pattern), text: try sorted.map { try $0.summary.text }.joined(separator: "\n"))
    }
}

extension PatternCollection.Entry {
    /// 1 件 150 トークン程度の要約。
    var summary: JSONValue {
        [
            "id": .string(pattern.id), "name": .string(pattern.name), "level": .string(pattern.level.rawValue), "description": .string(pattern.description),
            "elements": JSONValue(strings: pattern.elements), "signals": JSONValue(strings: pattern.when.signals), "skeleton": .string(skeleton.outline),
        ]
    }
}

public extension Skeleton {
    /// 骨格の要約: `callout〈着眼点〉 → cases〈説明〉＋図（繰り返し）`。
    var outline: String {
        blocks.map { item in
            var role = "", hasFigure = false
            item.block.walk(sid: "") { n in
                if role.isEmpty { role = n.main }
                if !n.figs.isEmpty { hasFigure = true }
            }
            var out = item.block.k
            if case .lead(let sym, _) = item.block.content { out += sym }
            out += role
            if hasFigure && item.block.k != "fig" { out += "＋図" }
            return out + (item.repeats == nil ? "" : "（繰り返し）")
        }.joined(separator: " → ")
    }
}
