import Foundation

/// rs-print/1（§4.9 の木の形）の検証。種類ごとの必須項目は §6.7 の表と同じ。
struct PrintChecker {
    private var bids: Set<String> = []
    /// `leader_to` は後のブロックも指せるので、最後にまとめて確かめる。
    private var leaders: [(path: String, bid: String)] = []
    private var issues: [Issue] = []

    static func check(_ json: JSONValue, _ issues: inout [Issue]) {
        var checker = PrintChecker()
        checker.document(json)
        issues += checker.issues
    }

    private static let numStyle = Shape.oneOf(["boxed", "circled", "paren", "black"])
    private static let documentShape = Shape.object([
        .required("format", .constant("rs-print/1")), .required("eid", .string), .required("rid", .string),
        .optional("chapter_id", .string), .required("sections", .array(.any, min: 0)), .optional("unused", .list(.string)),
    ])
    private static let sectionShape = Shape.object([
        .required("sid", .string),
        .optional("pattern", .object([.required("id", .string), .required("rev", .int(min: 1))])),
        .optional("head", .object([.optional("num", .text), .optional("num_style", numStyle), .optional("text", .text)])),
        .required("blocks", .array(.any, min: 0)),
    ])

    private mutating func document(_ json: JSONValue) {
        Self.documentShape.check(json, "", &issues)
        var sids: Set<String> = []
        for (i, section) in (json["sections"]?.arrayValue ?? []).enumerated() {
            let path = "sections[\(i)]"
            Self.sectionShape.check(section, path, &issues)
            if let sid = section["sid"]?.stringValue, !sids.insert(sid).inserted {
                issues.append(Issue(path: path + ".sid", message: "節の sid が重なっている: \(sid)"))
            }
            blocks(section["blocks"], path + ".blocks", depth: 0)
        }
        for leader in leaders where !bids.contains(leader.bid) {
            issues.append(Issue(path: leader.path, message: "指す先の bid が無い: \(leader.bid)"))
        }
    }

    private static let figure = Shape.prefixed("図の参照（obj:… か kocr://…）", ["obj:", "kocr://"])
    private static let side = Shape.object([.optional("head", .text), .required("fig", figure), .optional("caption", .text)])

    /// 主なフィールドと、`quote` を付けられるか。
    private static let kinds: [String: (fields: [Field], quotable: Bool)] = [
        "title": ([.required("text", .string)], false),
        "h": ([.required("text", .text), .optional("num", .text), .optional("num_style", numStyle)], false),
        "p": ([.required("smd", .string)], true),
        "lead": ([.required("sym", .oneOf(["➡", "⇨", "☞", "…", "○", "※"])), .required("smd", .text)], true),
        "formula": ([.required("tex", .string), .optional("boxed", .bool), .optional("label", .text)], false),
        "fig": ([
            .required("ref", figure), .required("size", .oneOf(["S", "M", "L", "full"])),
            .optional("side", .oneOf(["left", "right", "center"])), .optional("wrap", .bool), .optional("caption", .text),
            .optional("labels", .list(.text)),
        ], false),
        "figtable": ([.required("cols", .array(.any, min: 1)), .required("rows", .array(.any, min: 0))], false),
        "cases": ([.required("items", .array(.any, min: 1))], false),
        "strip": ([
            .required("frames", .array(.any, min: 1)), .optional("arrow", .object([.required("text", .text)])),
            .optional("after", .list(.any)),
        ], false),
        "pair": ([.required("left", side), .required("right", side), .optional("bracket_smd", .text)], false),
        "linked": ([
            .required("a", .object([.required("fig", figure)])), .required("b", .object([.required("fig", figure)])),
            .required("link", .object([.required("kind", .oneOf(["dashed", "arrow"])), .optional("label_smd", .text)])),
        ], false),
        "callout": ([.required("smd", .text), .optional("label", .text), .optional("leader_to", .string)], true),
        "ref": ([.required("label", .string), .required("blocks", .list(.any))], false),
        "steps": ([.required("items", .array(.any, min: 1))], false),
        "example": ([
            .required("problem_smd", .text), .optional("key_marks", .list(.string)), .required("solutions", .array(.any, min: 1)),
        ], true),
        "list": ([.required("items", .array(.any, min: 1))], false),
        "space": ([.required("h", .amount)], false),
        "keep": ([.required("ref", .prefixed("保全対象の参照（obj:…）", ["obj:"]))], false),
        "figslot": ([.required("w", .amount), .required("h", .amount), .optional("hint", .text)], false),
        "link": ([.required("to", .string), .required("smd", .text)], false),
    ]

    /// 複合ブロックの要素の配列。要素も `bid` を持つ。
    private static let elements: [String: [(key: String, fields: [Field], quotable: Bool)]] = [
        "figtable": [
            ("cols", [.optional("head", .text), .optional("fig", figure)], false),
            ("rows", [.optional("head", .text), .required("cells", .list(.text)), .optional("rel", .list(.text))], true),
        ],
        "cases": [
            ("items", [
                .required("label", .text), .required("cond_smd", .text), .required("smd", .text), .optional("fig", figure),
                .optional("result_smd", .text),
            ], true)
        ],
        "strip": [("frames", [.optional("label", .text), .required("fig", figure), .optional("caption_smd", .text)], false)],
        "steps": [("items", [.required("label", .text), .required("smd", .text)], true)],
        "example": [("solutions", [.required("label", .text), .required("blocks", .list(.any))], false)],
        "list": [("items", [.required("smd", .text)], true)],
    ]

    private mutating func blocks(_ value: JSONValue?, _ path: String, depth: Int) {
        for (i, item) in (value?.arrayValue ?? []).enumerated() { block(item, "\(path)[\(i)]", depth: depth) }
    }

    private mutating func block(_ value: JSONValue, _ path: String, depth: Int) {
        guard value.objectValue != nil else {
            issues.append(Issue(path: path, message: "オブジェクトでなければならない（\(value.typeName)）"))
            return
        }
        guard depth <= 4 else {
            issues.append(Issue(path: path, message: "入れ子が深すぎる（親をたどって 4 段まで）"))
            return
        }
        guard let k = value["k"]?.stringValue, let kind = Self.kinds[k] else {
            issues.append(Issue(path: path + ".k", message: "知らない種類: \(value["k"]?.stringValue ?? "（無い）")"))
            return
        }
        common(value, path, quotable: kind.quotable)
        Shape.object(kind.fields).check(value, path, &issues)

        for element in Self.elements[k] ?? [] {
            for (i, item) in (value[element.key]?.arrayValue ?? []).enumerated() {
                let child = "\(path).\(element.key)[\(i)]"
                common(item, child, quotable: element.quotable)
                Shape.object(element.fields).check(item, child, &issues)
                if k == "example" { blocks(item["blocks"], child + ".blocks", depth: depth + 2) }
            }
        }
        for key in ["left", "right", "a", "b"] where k == "pair" || k == "linked" {
            if let part = value[key] { common(part, path + "." + key, quotable: false) }
        }
        switch k {
        case "ref": blocks(value["blocks"], path + ".blocks", depth: depth + 1)
        case "strip": blocks(value["after"], path + ".after", depth: depth + 1)
        case "figtable": table(value, path)
        case "callout":
            if let bid = value["leader_to"]?.stringValue { leaders.append((path + ".leader_to", bid)) }
        default: break
        }
    }

    /// どのブロックと要素にも共通の項目。
    private mutating func common(_ value: JSONValue, _ path: String, quotable: Bool) {
        Shape.object([
            .required("bid", .string), .optional("src", .list(.bookSource)), .optional("lineage", .list(.string)),
            .optional("quote", .bool),
        ]).check(value, path, &issues)
        if let bid = value["bid"]?.stringValue, !bids.insert(bid).inserted {
            issues.append(Issue(path: path + ".bid", message: "bid が重なっている: \(bid)"))
        }
        if value["quote"]?.boolValue == true {
            if !quotable { issues.append(Issue(path: path + ".quote", message: "この種類には quote を付けられない")) }
            if value["src"]?.arrayValue?.isEmpty ?? true {
                issues.append(Issue(path: path + ".src", message: "quote には出典が 1 つ以上要る"))
            }
        }
    }

    private mutating func table(_ value: JSONValue, _ path: String) {
        let columns = value["cols"]?.arrayValue?.count ?? 0
        for (i, row) in (value["rows"]?.arrayValue ?? []).enumerated() {
            if let cells = row["cells"]?.arrayValue, cells.count != columns {
                issues.append(Issue(path: "\(path).rows[\(i)].cells", message: "列の数（\(columns)）と合わない（\(cells.count)）"))
            }
            if let rel = row["rel"]?.arrayValue, !rel.isEmpty, rel.count != columns - 1 {
                issues.append(Issue(path: "\(path).rows[\(i)].rel", message: "列の数 − 1（\(columns - 1)）と合わない（\(rel.count)）"))
            }
        }
    }
}
