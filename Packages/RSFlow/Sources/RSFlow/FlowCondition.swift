import Foundation
import RSFormat

/// 条件式（§15.4.4）。JSON で書かれた決まった演算子だけを評価し、任意のコードは実行しない。
public indirect enum FlowCondition: Equatable, Sendable {
    case all([FlowCondition])
    case any([FlowCondition])
    case not(FlowCondition)
    case compare(Comparison, JSONValue, JSONValue)

    public enum Comparison: String, CaseIterable, Sendable { case eq, ne, gte, lte, `in` }

    public static let operators = ["all", "any", "not"] + Comparison.allCases.map(\.rawValue)

    public init(json: JSONValue, at path: String = "") throws(FieldError) {
        guard let object = json.objectValue, object.count == 1, let member = object.members.first else {
            throw FieldError(path: path, message: "条件は、演算子 1 つだけのオブジェクトで書く")
        }
        let child = path + "." + member.key
        switch member.key {
        case "all", "any":
            guard let items = member.value.arrayValue else { throw FieldError(path: child, message: "条件の配列でなければならない") }
            var list: [FlowCondition] = []
            for (i, item) in items.enumerated() { list.append(try FlowCondition(json: item, at: "\(child)[\(i)]")) }
            self = member.key == "all" ? .all(list) : .any(list)
        case "not":
            self = .not(try FlowCondition(json: member.value, at: child))
        default:
            guard let op = Comparison(rawValue: member.key) else { throw FieldError(path: path, message: "知らない演算子: \(member.key)") }
            guard let pair = member.value.arrayValue, pair.count == 2 else {
                throw FieldError(path: child, message: "2 つの値の配列でなければならない")
            }
            self = .compare(op, pair[0], pair[1])
        }
    }

    public var json: JSONValue {
        switch self {
        case .all(let list): return ["all": .array(list.map(\.json))]
        case .any(let list): return ["any": .array(list.map(\.json))]
        case .not(let c): return ["not": c.json]
        case .compare(let op, let a, let b): return .object([op.rawValue: .array([a, b])])
        }
    }

    /// 成り立つか。材料が足りずに決まらないとき（`FlowScope.isPartial`）は nil。
    public func judge(_ scope: FlowScope) -> Bool? {
        switch self {
        case .all(let list):
            let results = list.map { $0.judge(scope) }
            return results.contains(false) ? false : results.contains(nil) ? nil : true
        case .any(let list):
            let results = list.map { $0.judge(scope) }
            return results.contains(true) ? true : results.contains(nil) ? nil : false
        case .not(let c):
            return c.judge(scope).map { !$0 }
        case .compare(let op, let lhs, let rhs):
            guard let a = scope.resolve(lhs), let b = scope.resolve(rhs) else { return nil }
            switch op {
            case .eq: return a == b
            case .ne: return a != b
            case .gte: return Self.order(a, b).map { $0 >= 0 } ?? false
            case .lte: return Self.order(a, b).map { $0 <= 0 } ?? false
            case .in: return b.arrayValue?.contains(a) ?? false
            }
        }
    }

    /// 数どうしか、文字列どうし（`$today` の日付）だけを比べられる。ほかの組み合わせは成り立たない扱い。
    private static func order(_ a: JSONValue, _ b: JSONValue) -> Int? {
        if let x = a.doubleValue, let y = b.doubleValue { return x < y ? -1 : x > y ? 1 : 0 }
        if let x = a.stringValue, let y = b.stringValue { return x < y ? -1 : x > y ? 1 : 0 }
        return nil
    }

    /// 式に出てくるすべての値（検証で変数の名前を調べるため）。
    var operands: [JSONValue] {
        switch self {
        case .all(let list), .any(let list): return list.flatMap(\.operands)
        case .not(let c): return c.operands
        case .compare(_, let a, let b): return [a, b]
        }
    }
}

/// 条件や引数の中の `$…` を値に置き換えるための材料。
public struct FlowScope: Sendable {
    /// `$event.*`
    public var event: JSONObject
    /// `$start.*`（そのステップを始めた事象の引数）
    public var start: JSONObject
    /// `$params.*`（差し込み → 段 → パターン、の順に効かせた後の値）
    public var params: JSONObject
    /// `$lap.n` などの残りの変数。名前（`$` を除く）で引く。
    public var variables: [String: JSONValue]
    /// きっかけの事象が手元に無いまま、今の状態から判定しているか。真なら、無い `$event.*` は null ではなく「分からない」。
    public var isPartial = false
    /// 「分からない」として扱う変数の名前。
    public var hidden: Set<String> = []

    public init(event: JSONObject = [:], start: JSONObject = [:], params: JSONObject = [:], variables: [String: JSONValue] = [:]) {
        self.event = event; self.start = start; self.params = params; self.variables = variables
    }

    /// 変数の値。無いものは null、分からないものは nil。
    private func lookup(_ name: Substring) -> JSONValue? {
        if hidden.contains(String(name)) { return nil }
        guard let dot = name.firstIndex(of: ".") else { return variables[String(name)] ?? .null }
        let field = String(name[name.index(after: dot)...])
        let missing: JSONValue? = isPartial ? Optional<JSONValue>.none : JSONValue.null
        switch name[..<dot] {
        case "event": return event[field] ?? missing
        case "start": return start[field] ?? missing
        case "params": return params[field] ?? .null
        default: return variables[String(name)] ?? .null
        }
    }

    /// 値の中の参照を置き換える（`{"kind":"region","rid":"$event.rid"}` のような入れ子も）。分からないものを含めば nil。
    public func resolve(_ value: JSONValue) -> JSONValue? {
        switch value {
        case .string(let s):
            return s.hasPrefix("$") ? lookup(s.dropFirst()) : value
        case .array(let items):
            let out = items.compactMap(resolve)
            return out.count == items.count ? .array(out) : nil
        case .object(let o):
            return resolve(o).map(JSONValue.object)
        default:
            return value
        }
    }

    public func resolve(_ object: JSONObject) -> JSONObject? {
        var out = JSONObject()
        for member in object.members {
            guard let value = resolve(member.value) else { return nil }
            out[member.key] = value
        }
        return out
    }

    /// 事象の引数が `where` に合うか。
    public func matches(_ filter: JSONObject, _ args: JSONObject) -> Bool {
        filter.members.allSatisfy { member in
            let actual = args[member.key] ?? .null
            if let object = member.value.objectValue, object.count == 1, let other = object["ne"] { return actual != resolve(other) }
            return actual == resolve(member.value)
        }
    }
}

extension JSONValue {
    /// 値の中に出てくる変数の名前（`$` を除く）。
    var variableNames: [String] {
        switch self {
        case .string(let s): return s.hasPrefix("$") ? [String(s.dropFirst())] : []
        case .array(let items): return items.flatMap(\.variableNames)
        case .object(let o): return o.members.flatMap(\.value.variableNames)
        default: return []
        }
    }
}
