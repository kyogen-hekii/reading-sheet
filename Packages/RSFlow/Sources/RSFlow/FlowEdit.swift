import Foundation
import RSFormat

/// 実行中の周回への差し込みの、編集 1 つ（§15.4.7）。
public enum FlowEdit: Equatable, Sendable {
    /// ステップを足す。`after` が nil なら先頭
    case insert(after: String?, step: FlowStep)
    /// ステップの項目を変える。`path` は `offer.text` のような形で、配列の中には入れない（配列ごと置き換える）
    case set(sid: String, path: String, value: JSONValue)
    /// 引数を変える（`params.<name>`）
    case setParameter(name: String, value: JSONValue)
    case disable(sid: String)
    case enable(sid: String)
    /// 表示順を変える。`after` が nil なら先頭
    case move(sid: String, after: String?)

    init(json: JSONValue, at path: String) throws(FieldError) {
        var r = try FieldReader(json, at: path)
        let kind = try r.string("edit")
        switch kind {
        case "insert":
            self = .insert(after: try r.optionalString("after"), step: try FlowStep(json: try r.required("step"), at: r.path("step")))
        case "set":
            let field = try r.string("path")
            if let sid = try r.optionalString("sid") {
                self = .set(sid: sid, path: field, value: try r.required("value"))
            } else if field.hasPrefix("params."), field.count > "params.".count {
                self = .setParameter(name: String(field.dropFirst("params.".count)), value: try r.required("value"))
            } else {
                throw FieldError(path: r.path("path"), message: "sid が無いときは params.… だけを変えられる: \(field)")
            }
        case "disable": self = .disable(sid: try r.string("sid"))
        case "enable": self = .enable(sid: try r.string("sid"))
        case "move": self = .move(sid: try r.string("sid"), after: try r.optionalString("after"))
        default: throw FieldError(path: r.path("edit"), message: "知らない編集: \(kind)")
        }
    }

    public init(json: JSONValue) throws(FieldError) { try self.init(json: json, at: "") }

    public var json: JSONValue {
        func after(_ sid: String?) -> JSONValue { sid.map(JSONValue.string) ?? .null }
        switch self {
        case let .insert(sid, step): return ["edit": "insert", "after": after(sid), "step": step.json]
        case let .set(sid, path, value): return ["edit": "set", "sid": .string(sid), "path": .string(path), "value": value]
        case let .setParameter(name, value): return ["edit": "set", "path": .string("params." + name), "value": value]
        case let .disable(sid): return ["edit": "disable", "sid": .string(sid)]
        case let .enable(sid): return ["edit": "enable", "sid": .string(sid)]
        case let .move(sid, target): return ["edit": "move", "sid": .string(sid), "after": after(target)]
        }
    }

    /// `u-<番号>`
    static func isUserStepID(_ sid: String) -> Bool {
        sid.hasPrefix("u-") && sid.count > 2 && sid.dropFirst(2).allSatisfy { $0.isASCII && $0.isNumber }
    }
}

/// パターンに差し込みを重ねる。
struct FlowOverlay {
    private(set) var pattern: FlowPattern
    /// 差し込みで変えた引数。段の引数より強い（§15.4.2 の `params`）。
    private(set) var parameters: JSONObject = [:]

    init(_ pattern: FlowPattern) { self.pattern = pattern }

    mutating func apply(_ edit: FlowEdit) throws(FieldError) {
        switch edit {
        case let .insert(after, step):
            if pattern.step(step.sid) != nil { throw FieldError(path: "step.sid", message: "同じ sid のステップがある: \(step.sid)") }
            pattern.steps.insert(step, at: try position(after: after))
        case let .set(sid, path, value):
            let i = try index(of: sid)
            guard path != "sid" else { throw FieldError(path: "path", message: "sid は変えられない") }
            var json = pattern.steps[i].json
            guard Self.write(value, to: path.split(separator: ".", omittingEmptySubsequences: false).map(String.init)[...], in: &json) else {
                throw FieldError(path: "path", message: "書き込めない場所: \(path)")
            }
            pattern.steps[i] = try FlowStep(json: json)
        case let .setParameter(name, value):
            guard pattern.params[name] != nil else { throw FieldError(path: "path", message: "パターンに無い引数: \(name)") }
            parameters[name] = value
        case .disable(let sid): pattern.steps[try index(of: sid)].isEnabled = false
        case .enable(let sid): pattern.steps[try index(of: sid)].isEnabled = true
        case let .move(sid, after):
            guard sid != after else { throw FieldError(path: "after", message: "自分の後ろには動かせない") }
            let from = try index(of: sid)
            if let after { _ = try index(of: after) }
            let step = pattern.steps.remove(at: from)
            pattern.steps.insert(step, at: try position(after: after))
        }
    }

    private func index(of sid: String) throws(FieldError) -> Int {
        guard let i = pattern.steps.firstIndex(where: { $0.sid == sid }) else {
            throw FieldError(path: "sid", message: "無いステップを指している: \(sid)")
        }
        return i
    }

    /// 足す場所の目印が無くなっていても、足すステップそのものは生かす（並びは表示の順番だけなので、末尾に置く）。
    private func position(after sid: String?) throws(FieldError) -> Int {
        guard let sid else { return 0 }
        return pattern.steps.firstIndex { $0.sid == sid }.map { $0 + 1 } ?? pattern.steps.count
    }

    private static func write(_ value: JSONValue, to path: ArraySlice<String>, in json: inout JSONValue) -> Bool {
        guard let key = path.first, !key.isEmpty, var object = json.objectValue else { return false }
        if path.count == 1 {
            object[key] = value
        } else {
            var child = object[key] ?? .object([:])
            guard write(value, to: path.dropFirst(), in: &child) else { return false }
            object[key] = child
        }
        json = .object(object)
        return true
    }
}
