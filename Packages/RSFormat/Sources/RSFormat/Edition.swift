import Foundation

/// edition.json（rs-edition/1）。清書 1 回の記録（§4.9）。
public struct EditionMeta: Equatable, Sendable {
    /// 原文から決定論的に作った初版の ID の接頭辞。
    public static let originalIDPrefix = "e-original-"
    public static func isOriginalID(_ eid: String) -> Bool { eid.hasPrefix(originalIDPrefix) }

    public static let format = "rs-edition/1"

    /// この版をどう作ったか。`restore`（前の版に戻した）は版のファイルを作らないので、ここには無い。
    public enum Reason: String, CaseIterable, Sendable {
        case original, typeset, akapen, manual
        case patternApply = "pattern_apply"
    }

    public var eid: String
    public var rid: String
    public var sheetID: UUID
    public var createdAt: String
    public var lap: Int?
    public var lapKind: String?
    /// 前の版。初版なら nil。
    public var parent: String?
    public var reason: Reason
    /// `job`・`patterns_used`・`inputs`・`engine`・`stats` など。
    public var details: JSONObject

    public init(
        eid: String, rid: String, sheetID: UUID, createdAt: String, lap: Int?, lapKind: String?, parent: String?,
        reason: Reason, details: JSONObject = JSONObject()
    ) {
        self.eid = eid; self.rid = rid; self.sheetID = sheetID; self.createdAt = createdAt
        self.lap = lap; self.lapKind = lapKind; self.parent = parent; self.reason = reason; self.details = details
    }

    public init(json value: JSONValue) throws(FieldError) {
        var r = try FieldReader(value)
        let format = try r.string("format")
        guard format == Self.format else { throw FieldError(path: "format", message: "知らない形式: \(format)") }
        eid = try r.string("eid")
        rid = try r.string("rid")
        sheetID = try r.uuid("sheet_id")
        createdAt = try r.string("created_at")
        lap = try r.optionalInt("lap")
        lapKind = try r.optionalString("lap_kind")
        parent = try r.optionalString("parent")
        let name = try r.string("reason")
        guard let reason = Reason(rawValue: name) else { throw FieldError(path: "reason", message: "知らない値: \(name)") }
        self.reason = reason
        details = r.rest
    }

    public var json: JSONValue {
        var o: JSONObject = [
            "format": .string(Self.format), "eid": .string(eid), "rid": .string(rid), "sheet_id": .string(sheetID.rsString),
            "created_at": .string(createdAt),
        ]
        o.put("lap", lap.map { JSONValue($0) })
        o.put("lap_kind", lapKind.map(JSONValue.string))
        o["parent"] = parent.map(JSONValue.string) ?? .null
        o["reason"] = .string(reason.rawValue)
        o.appendMissing(from: details)
        return .object(o)
    }
}

/// 不変の版 1 つ。印刷層の中身の解釈（DSL とレイアウト）は RKTypeset が持つので、ここでは JSON のまま渡す。
public struct Edition: Equatable, Sendable {
    public var meta: EditionMeta
    /// print.json（rs-print/1）
    public var print: JSONValue
    /// layout.json。無くても作り直せる。
    public var layout: JSONValue?

    public init(meta: EditionMeta, print: JSONValue, layout: JSONValue? = nil) {
        self.meta = meta; self.print = print; self.layout = layout
    }
}

extension SheetPackage {
    /// 版を不変のファイルとして書く。3 つのファイルを仮のフォルダに書いてから名前を変えるので、半端な版は見えない。
    /// 同じ中身なら何度呼んでもよい。違う中身で同じ `eid` なら投げる。
    @discardableResult
    public func writeEdition(_ edition: Edition) throws -> String {
        let eid = edition.meta.eid
        try Self.checkName(eid)
        var issues = Schema.validate(edition.print, kind: .print).filter { $0.severity == .error }
        for key in ["eid", "rid"] {
            let expected = key == "eid" ? eid : edition.meta.rid
            if edition.print[key]?.stringValue != expected {
                issues.append(Issue(path: key, message: "edition.json の \(key)（\(expected)）と合わない"))
            }
        }
        if edition.meta.sheetID != manifest.sheetID {
            issues.append(Issue(path: "sheet_id", message: "このシートの版ではない"))
        }
        guard issues.isEmpty else { throw PackageError.invalid(issues) }

        let root = url.appending(path: "editions")
        let destination = root.appending(path: eid)
        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            guard try self.edition(eid) == edition else { throw PackageError.editionExists(eid) }
            return eid
        }
        let temporary = root.appending(path: ".tmp-\(eid)-\(RSID.random(6))")
        try fm.createDirectory(at: temporary, withIntermediateDirectories: true)
        do {
            try edition.meta.json.prettyPrinted().write(to: temporary.appending(path: "edition.json"))
            try edition.print.prettyPrinted().write(to: temporary.appending(path: "print.json"))
            try edition.layout?.serialized().write(to: temporary.appending(path: "layout.json"))
            try fm.moveItem(at: temporary, to: destination)
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
        return eid
    }

    public func edition(_ eid: String) throws -> Edition {
        try Self.checkName(eid)
        let directory = url.appending(path: "editions").appending(path: eid)
        guard let meta = try? Data(contentsOf: directory.appending(path: "edition.json")),
            let print = try? Data(contentsOf: directory.appending(path: "print.json"))
        else { throw PackageError.editionMissing(eid) }
        return Edition(
            meta: try EditionMeta(json: try JSONValue(parsing: meta)), print: try JSONValue(parsing: print),
            layout: (try? Data(contentsOf: directory.appending(path: "layout.json"))).flatMap { try? JSONValue(parsing: $0) })
    }

    /// 採用されなかった版も含む、すべての版（新しい順）。書きかけの仮のフォルダは含まない。
    public func editionIDs() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: url.appending(path: "editions").path)) ?? [])
            .filter { !$0.hasPrefix(".") }.sorted { utf8Less($1, $0) }
    }

    /// `eid` は同期されたファイルから来るので、フォルダの外を指せないことを確かめる。
    static func checkName(_ name: String) throws {
        let isSafe = !name.isEmpty && !name.hasPrefix(".") && name.utf8.allSatisfy { c in
            (0x30...0x39).contains(c) || (0x41...0x5A).contains(c) || (0x61...0x7A).contains(c)
                || c == UInt8(ascii: "-") || c == UInt8(ascii: "_") || c == UInt8(ascii: ".")
        }
        guard isSafe else { throw PackageError.unsafeName(name) }
    }
}
