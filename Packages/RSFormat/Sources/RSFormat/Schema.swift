import Foundation

/// 検証で見つかった問題。
public struct Issue: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Severity: Sendable {
        /// 採用しない。
        case error
        /// 使えるが、知らせる（知らない op など）。
        case warning
    }
    public var severity: Severity
    /// `sections[0].blocks[3].smd` の形
    public var path: String
    public var message: String

    public init(_ severity: Severity = .error, path: String, message: String) {
        self.severity = severity; self.path = path; self.message = message
    }
    public var description: String { path.isEmpty ? message : "\(path): \(message)" }
}

public enum SchemaKind: String, CaseIterable, Sendable {
    case sheet, op, print, pattern, flow, delivery, book, routing, budget
}

/// 形式の検証（§3.4 の `Schema.validate`）。
///
/// 見るのは形（必須の項目・型・列挙・参照の書き方）だけ。運び方の語彙との照合は `FlowValidate`、
/// 版の参照先や原文の一致は `RKTypeset.validate` が受け持つ。知らないフィールドは問題にしない（§4.18）。
public enum Schema {
    public static func validate(_ json: JSONValue, kind: SchemaKind) -> [Issue] {
        var issues: [Issue] = []
        switch kind {
        case .sheet: sheet.check(json, "", &issues)
        case .op: checkOp(json, &issues)
        case .print: PrintChecker.check(json, &issues)
        case .pattern: pattern.check(json, "", &issues)
        case .flow: flow.check(json, "", &issues)
        case .delivery: delivery.check(json, "", &issues)
        case .book: book.check(json, "", &issues)
        case .routing: routing.check(json, "", &issues)
        case .budget: budget.check(json, "", &issues)
        }
        return issues
    }

    /// ファイルの中身から検証する。JSON として読めなければ、それを問題として返す。
    public static func validate(_ data: Data, kind: SchemaKind) -> [Issue] {
        do {
            return validate(try JSONValue(parsing: data), kind: kind)
        } catch {
            return [Issue(path: "", message: "JSON として読めない: \(error)")]
        }
    }

    private static func checkOp(_ json: JSONValue, _ issues: inout [Issue]) {
        do {
            let op = try Op(json: json)
            if ScopedID(op.id)?.kind != .op {
                issues.append(Issue(path: "id", message: "`<device_id>.<session_id>.<連番>` の形ではない: \(op.id)"))
            }
            switch op.body {
            case .invalid(_, _, let error): issues.append(Issue(path: error.path, message: error.message))
            case .unknown(let name, _): issues.append(Issue(.warning, path: "op", message: "知らない op: \(name)（v\(op.v)）"))
            default: break
            }
        } catch {
            issues.append(Issue(path: error.path, message: error.message))
        }
    }
}

// MARK: - 形の書き方

struct Field: Sendable {
    let key: String
    let shape: Shape
    let isRequired: Bool
    static func required(_ key: String, _ shape: Shape) -> Field { Field(key: key, shape: shape, isRequired: true) }
    static func optional(_ key: String, _ shape: Shape) -> Field { Field(key: key, shape: shape, isRequired: false) }
}

indirect enum Shape: Sendable {
    case any
    /// 空でない文字列
    case string
    /// 空でもよい文字列
    case text
    case bool
    case int(min: Int)
    case number(min: Double, max: Double)
    case constant(String)
    case oneOf([String])
    case matching(String, @Sendable (String) -> Bool)
    case array(Shape, min: Int)
    case object([Field])
    /// キーが自由なオブジェクト
    case map(Shape)
    case nullable(Shape)
    case custom(@Sendable (JSONValue, String, inout [Issue]) -> Void)

    static func list(_ shape: Shape) -> Shape { .array(shape, min: 0) }
    static let amount = Shape.number(min: 0, max: .infinity)

    func check(_ value: JSONValue, _ path: String, _ issues: inout [Issue]) {
        func fail(_ message: String) { issues.append(Issue(path: path, message: message)) }
        func expect(_ name: String) { fail("\(name)でなければならない（\(value.typeName)）") }
        switch self {
        case .any: return
        case .string:
            guard let s = value.stringValue else { return expect("文字列") }
            if s.isEmpty { fail("空にできない") }
        case .text:
            if value.stringValue == nil { expect("文字列") }
        case .bool:
            if value.boolValue == nil { expect("真偽") }
        case .int(let min):
            guard let i = value.intValue else { return expect("整数") }
            if i < min { fail("\(min) 以上でなければならない（\(i)）") }
        case let .number(min, max):
            guard let d = value.doubleValue else { return expect("数") }
            if d < min || d > max { fail("範囲の外（\(d)）") }
        case .constant(let expected):
            guard let s = value.stringValue else { return expect("文字列") }
            if s != expected { fail("\(expected) でなければならない（\(s)）") }
        case .oneOf(let options):
            guard let s = value.stringValue else { return expect("文字列") }
            if !options.contains(s) { fail("\(options.joined(separator: " / ")) のどれかでなければならない（\(s)）") }
        case let .matching(name, test):
            guard let s = value.stringValue else { return expect("文字列") }
            if !test(s) { fail("\(name)の形ではない: \(s)") }
        case let .array(shape, min):
            guard let items = value.arrayValue else { return expect("配列") }
            if items.count < min { fail("\(min) 件以上が要る") }
            for (i, item) in items.enumerated() { shape.check(item, "\(path)[\(i)]", &issues) }
        case .object(let fields):
            guard let object = value.objectValue else { return expect("オブジェクト") }
            for field in fields {
                let child = path.isEmpty ? field.key : path + "." + field.key
                if let v = object[field.key] {
                    // 任意の項目の null は「無い」と同じに扱う。
                    if v.isNull, !field.isRequired { continue }
                    field.shape.check(v, child, &issues)
                } else if field.isRequired {
                    issues.append(Issue(path: child, message: "必須の項目が無い"))
                }
            }
        case .map(let shape):
            guard let object = value.objectValue else { return expect("オブジェクト") }
            for member in object.members { shape.check(member.value, path + "." + member.key, &issues) }
        case .nullable(let shape):
            if !value.isNull { shape.check(value, path, &issues) }
        case .custom(let body):
            body(value, path, &issues)
        }
    }

    // よく使う形
    static let timestamp = Shape.matching("日時（RFC 3339）") { Timestamp.parse($0) != nil }
    static let day = Shape.matching("日付（yyyy-mm-dd）", Timestamp.isDay)
    static let uuid = Shape.matching("UUID") { UUID(rsString: $0) != nil }
    static let sha256 = Shape.matching("sha256") { s in s.utf8.count == 64 && s.utf8.allSatisfy { hexDigit($0) != nil } }
    static let box = Shape.custom { value, path, issues in
        guard let items = value.arrayValue, items.count == 4, items.allSatisfy({ $0.doubleValue != nil }) else {
            issues.append(Issue(path: path, message: "[x, y, 幅, 高さ] の 4 つの数でなければならない"))
            return
        }
    }
    static func prefixed(_ name: String, _ prefixes: [String]) -> Shape {
        .matching(name) { s in prefixes.contains { s.hasPrefix($0) && s.count > $0.count } }
    }
    static func dated(_ prefix: String) -> Shape {
        .matching("\(prefix)-<yyyymmdd>-<4桁>") { s in
            let parts = s.split(separator: "-", omittingEmptySubsequences: false)
            return parts.count == 3 && parts[0] == prefix && parts[1].count == 8 && parts[1].allSatisfy(\.isNumber)
                && parts[2].count == 4
        }
    }
    static let bookSource = Shape.prefixed("本の出典（kocr://…）", ["kocr://"])
    static let lapKind = Shape.oneOf(["pass", "deepen", "reharvest"])
    /// フォルダの外を指さない相対パス
    static let relativePath = Shape.matching("相対パス") { s in
        !s.isEmpty && !s.hasPrefix("/") && !s.contains("\\") && !s.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0.isEmpty }
    }
}

// MARK: - それぞれの形式

extension Schema {
    static let sheet = Shape.object([
        .required("format", .constant(SheetManifest.format)), .required("min_reader", .string),
        .required("sheet_id", .uuid), .required("book_id", .string), .required("created_at", .timestamp),
        .required("created_by", .string),
        .required("geometry", .object([
            .required("unit", .constant("pt")), .required("width", .number(min: 1, max: 100_000)),
            .required("margin", .amount), .required("page_height", .number(min: 1, max: 100_000)),
        ])),
        .required("title", .text),
    ])

    /// rs-pattern/1（§7.4）
    static let pattern = Shape.object([
        .required("format", .constant("rs-pattern/1")), .required("id", .dated("pt")), .required("name", .string),
        .required("level", .oneOf(["block", "section", "region"])), .required("rev", .int(min: 1)),
        .required("status", .oneOf(["candidate", "active", "paused", "retired", "rejected", "withdrawn"])),
        .required("origin", .custom { value, path, issues in
            Shape.object([.required("kind", .oneOf(["handout", "sheet"]))]).check(value, path, &issues)
            switch value["kind"]?.stringValue {
            case "handout":
                Shape.object([
                    .required("doc", .string), .required("page", .int(min: 1)), .required("bbox", .box),
                    .required("uri", .prefixed("実物の URI", ["rs://origin/"])),
                ]).check(value, path, &issues)
            case "sheet":
                Shape.object([
                    .required("book_id", .string), .required("sheet_id", .uuid), .required("lap", .int(min: 1)),
                    .required("rid", .string), .required("bbox", .box), .required("uri", .prefixed("シートの URI", ["rs://sheet/"])),
                    .required("nominated_at", .timestamp),
                ]).check(value, path, &issues)
            default: break
            }
        }),
        .required("description", .text), .required("elements", .list(.string)), .required("skeleton", .string),
        .optional("example", .string),
        .required("when", .object([
            .required("book_types", .list(.string)), .required("lap_kinds", .list(.lapKind)),
            .required("signals", .list(.string)), .optional("note", .text),
        ])),
        .optional("tidy", .oneOf(["pending", "done"])), .required("parents", .list(.string)),
        .optional("superseded_by", .string), .required("changelog", .array(changelogEntry, min: 1)),
    ])

    private static let changelogEntry = Shape.object([
        .required("rev", .int(min: 1)), .required("at", .timestamp), .required("by", .string), .required("reason", .text),
    ])

    /// kocr-note/1 の目録（§8.2）
    static let delivery = Shape.object([
        .required("format", .constant("kocr-note/1")), .required("book_id", .string),
        .required("delivery_version", .int(min: 1)), .required("generated_at", .timestamp),
        .required("files", .array(.object([
            .required("path", .relativePath), .required("sha256", .sha256), .required("bytes", .int(min: 0)),
        ]), min: 1)),
        .optional("changes", .object([.required("since", .int(min: 0))])),
    ])

    /// kocr-note/1 の book.json（§8.3）
    static let book = Shape.object([
        .required("format", .constant("kocr-note/1")), .required("book_id", .string), .required("title", .string),
        .required("authors", .list(.string)), .required("source_type", .string), .required("lang", .string),
        .required("capture", .object([.required("first_seq", .int(min: 0)), .required("last_seq", .int(min: 0))])),
        .required("chapters", .array(.object([
            .required("chapter_id", .string), .required("index", .int(min: 0)), .required("title", .text),
            .required("seq_start", .int(min: 0)), .required("seq_end", .int(min: 0)), .optional("md", .relativePath),
            .optional("audio", .relativePath), .optional("timing", .relativePath),
        ]), min: 1)),
        .required("figures", .list(.object([
            .required("fig_id", .string), .required("seq", .int(min: 0)), .required("order", .int(min: 0)),
            .required("chapter_id", .string), .optional("caption", .text), .optional("internal_text", .text),
            .required("file", .relativePath), .required("w", .int(min: 1)), .required("h", .int(min: 1)),
            .required("anchor", .object([.required("seq", .int(min: 0)), .required("idx", .int(min: 0))])),
        ]))),
        .optional("tts", .any),
    ])

    /// rs-routing/1（§4.14）
    static let routing = Shape.object([
        .required("format", .constant("rs-routing/1")),
        .required("roles", .map(.object([
            .required("provider", .string), .required("model", .string), .required("max_tokens", .int(min: 1)),
            .optional("effort", .oneOf(["low", "medium", "high", "xhigh", "max"])),
            .optional("cache_ttl", .oneOf(["5m", "1h"])), .optional("tools", .list(.string)), .optional("path", .string),
        ]))),
        .optional("fallbacks", .map(.list(.string))),
    ])

    /// rs-budget/1（§4.14・§6.10）
    static let budget = Shape.object([
        .required("format", .constant("rs-budget/1")), .required("currency", .constant("USD")),
        .required("per_ask", .amount), .required("per_region_job", .amount), .required("per_sheet_job", .amount),
        .required("per_day", .amount), .required("per_book", .amount), .required("per_month", .amount),
        .required("on_exceed", .oneOf(["confirm", "deny"])),
    ])
}

// MARK: - rs-flow/1（§15.4.2・§15.4.3）

extension Schema {
    public static let maxFlowSteps = 200

    static let flow = Shape.object([
        .required("format", .constant("rs-flow/1")), .required("id", .dated("wf")), .optional("key", .string),
        .required("slot", .oneOf(["lap", "typeset", "landing", "promotion", "extra"])), .required("name", .string),
        .required("rev", .int(min: 1)), .required("status", .oneOf(["candidate", "active", "paused", "retired", "withdrawn"])),
        .required("requires", .object([.required("vocab", .prefixed("語彙の版", ["rs-flow-vocab/"]))])),
        .required("origin", .object([.required("kind", .oneOf(["seed", "practice", "copy"]))])),
        .optional("description", .text), .optional("params", .map(.any)),
        .optional("phases", .list(.object([
            .required("id", .string), .optional("lap_kind", .lapKind), .optional("params", .map(.any)),
        ]))),
        .required("steps", .custom { value, path, issues in
            Shape.list(flowStep).check(value, path, &issues)
            if let count = value.arrayValue?.count, count > maxFlowSteps {
                issues.append(Issue(path: path, message: "ステップは \(maxFlowSteps) 件まで（\(count) 件）"))
            }
        }),
        .required("changelog", .array(changelogEntry, min: 1)), .required("parents", .list(.any)),
        .optional("superseded_by", .string),
    ])

    /// ステップ 1 つの形。差し込み（`flow.run.patch` の `insert`）の検証にも使う。
    public static func validateFlowStep(_ json: JSONValue, path: String = "") -> [Issue] {
        var issues: [Issue] = []
        flowStep.check(json, path, &issues)
        return issues
    }

    private static let flowTrigger = Shape.object([.required("event", .string), .optional("where", .map(.any))])

    static let flowStep = Shape.object([
        .required("sid", .string), .required("title", .string), .required("actor", .oneOf(["app", "llm", "user"])),
        .optional("phase", .string), .required("on", flowTrigger), .optional("if", flowCondition),
        .optional("do", .list(.object([.required("action", .string), .optional("args", .map(.any))]))),
        .required("confirm", .oneOf(["auto", "chip", "ask", "none"])),
        .optional("offer", .object([
            .required("text", .string), .required("place", .oneOf(["lap_mark", "region_header", "player", "toast"])),
            .optional("ttl_h", .amount),
            .optional("options", .list(.object([.required("text", .string), .required("args", .map(.any))]))),
        ])),
        .optional("done_on", .array(flowTrigger, min: 1)),
        .required("repeat", .oneOf(["once", "per_lap", "per_chapter", "per_region_edition", "per_thread", "per_event"])),
        .optional("cooldown_s", .amount), .optional("catch_up", .bool),
        .optional("on_fail", .object([.optional("retry", .int(min: 0)), .required("then", .oneOf(["chip", "skip", "hold"]))])),
        .optional("enabled", .bool),
        .required("origin", .object([
            .required("kind", .oneOf(["requirement", "proposal", "practice"])), .optional("refs", .list(.string)),
            .optional("note", .text),
        ])),
    ])

    /// 条件式: 演算子 1 つだけのオブジェクト。変数の名前は `FlowValidate` が語彙と照らす。
    static let flowCondition = Shape.custom(checkCondition)

    @Sendable private static func checkCondition(_ value: JSONValue, _ path: String, _ issues: inout [Issue]) {
        guard let object = value.objectValue, object.count == 1, let (name, argument) = object.members.first.map({ ($0.key, $0.value) })
        else {
            issues.append(Issue(path: path, message: "条件は、演算子 1 つだけのオブジェクトで書く"))
            return
        }
        let child = path + "." + name
        switch name {
        case "all", "any":
            guard let items = argument.arrayValue else {
                issues.append(Issue(path: child, message: "条件の配列でなければならない"))
                return
            }
            for (i, item) in items.enumerated() { checkCondition(item, "\(child)[\(i)]", &issues) }
        case "not":
            checkCondition(argument, child, &issues)
        case "eq", "ne", "gte", "lte", "in":
            guard argument.arrayValue?.count == 2 else {
                issues.append(Issue(path: child, message: "2 つの値の配列でなければならない"))
                return
            }
        default:
            issues.append(Issue(path: path, message: "知らない演算子: \(name)"))
        }
    }
}
