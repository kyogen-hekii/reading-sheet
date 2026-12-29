import Foundation

/// 操作ログの 1 行（§4.5）。
///
/// どの op も「絶対値を書く」形なので、同じ op の集まりからは、届いた順番によらず同じ状態になる。
public struct Op: Equatable, Sendable {
    public static let currentVersion = 1

    public var v: Int
    /// `<device_id>.<session_id>.<連番>`
    public var id: String
    public var hlc: HLCTime
    /// undo の単位。
    public var grp: String?
    public var lap: Int?
    public var body: OpBody
    /// 知っている op に付いていた未知のフィールド。そのまま書き戻す。
    public var extra: JSONObject

    public init(id: String, hlc: HLCTime, grp: String?, lap: Int?, body: OpBody, extra: JSONObject = JSONObject()) {
        self.v = Self.currentVersion
        self.id = id
        self.hlc = hlc
        self.grp = grp
        self.lap = lap
        self.body = body
        self.extra = extra
    }

    /// 状態に反映できるか。未知の op と壊れた op は保持するだけにする。
    public var isApplicable: Bool {
        switch body {
        case .unknown, .invalid: return false
        default: return true
        }
    }
}

public enum OpBody: Equatable, Sendable {
    case sheetSet(path: String, value: JSONValue)
    case lapStart(lap: Int, kind: String)
    case regionAdd(RegionAdd)
    case regionSet(rid: String, path: String, value: JSONValue)

    case inkAdd(InkAdd)
    case inkDel(sids: [UUID])
    case inkXform(items: [StrokeTransform])
    case inkStyle(sids: [UUID], color: [Double]?, inkType: String?)
    case inkAnchor(items: [StrokeAnchor])
    case inkTag(sids: [UUID], add: [String], remove: [String], shape: JSONValue?)

    case objAdd(ObjectAdd)
    /// `set` のキーは `anchor`・`size`・`z`・`props.a.state` のようなパス。
    case objSet(oid: UUID, set: JSONObject)
    case objDel(oid: UUID)

    case edAdopt(rid: String, eid: String, prev: String?)
    case edOverride(eid: String, bid: String, set: JSONObject)
    case edInsert(EditionInsert)
    case edUninsert(rid: String, iid: String)

    case assetAdd(AssetAdd)
    case patNominate(PatternNomination)
    case undo(grp: String)
    case redo(grp: String)

    /// PDF 文書のページ。並べ方の決まりは設計が 2 通りに読めるので、項目を保つところまでにしてある（NOTES）。
    case pageAdd(pid: String, fields: JSONObject)
    case pageMove(pid: String, fields: JSONObject)
    case pageDel(pid: String)
    case pageSet(pid: String, path: String, value: JSONValue)

    /// `flow.*`。中身の解釈は RSFlow が持つ（コア層は運び方を知らない。§3.2・§15.1）。
    case flow(name: String, payload: JSONObject)

    /// 知らない op。元の行をそのまま書き戻す。これを含むシートは読み取り専用で開く。
    case unknown(name: String, line: Data)
    /// 名前は知っているが、必須の項目が無い・型が違う op。状態には反映せず、元の行を保つ。
    case invalid(name: String, line: Data, error: FieldError)
}

public struct RegionAdd: Equatable, Sendable {
    public var rid: String
    public var kind: String
    public var chapterID: String?
    public var title: String?
    /// 分数インデックス
    public var order: String
    public init(rid: String, kind: String, chapterID: String? = nil, title: String? = nil, order: String) {
        self.rid = rid; self.kind = kind; self.chapterID = chapterID; self.title = title; self.order = order
    }
}

public struct InkAdd: Equatable, Sendable {
    /// ストロークの実体との結合キー。inkc の中の同じ `sid` のレコードを指す。
    public var sid: UUID
    /// 実体を探す場所の手がかり。ここに無ければ、シートのほかの inkc を探す。
    public var chunk: String
    /// 書いたときのリージョン。今のリージョンは有効なアンカーで決まる。
    public var rid: String
    public var anchor: Anchor
    public var tags: [String]
    public init(sid: UUID, chunk: String, rid: String, anchor: Anchor, tags: [String] = []) {
        self.sid = sid; self.chunk = chunk; self.rid = rid; self.anchor = anchor; self.tags = tags
    }
}

public struct StrokeTransform: Equatable, Sendable {
    public var sid: UUID
    /// 回転と拡縮だけの絶対値。inkc の `xf` を置き換える（掛け合わせない）。
    public var m: Linear2D
    public init(sid: UUID, m: Linear2D) { self.sid = sid; self.m = m }
}

public struct StrokeAnchor: Equatable, Sendable {
    public var sid: UUID
    public var anchor: Anchor
    public init(sid: UUID, anchor: Anchor) { self.sid = sid; self.anchor = anchor }
}

public struct ObjectAdd: Equatable, Sendable {
    public var oid: UUID
    public var kind: String
    public var rid: String
    public var anchor: Anchor
    public var size: [Double]
    public var z: String
    public var props: JSONObject
    public init(oid: UUID, kind: String, rid: String, anchor: Anchor, size: [Double], z: String, props: JSONObject) {
        self.oid = oid; self.kind = kind; self.rid = rid; self.anchor = anchor
        self.size = size; self.z = z; self.props = props
    }
}

public struct EditionInsert: Equatable, Sendable {
    public var rid: String
    public var eid: String?
    public var iid: String
    /// 直前のブロックの `bid`。
    public var after: String?
    /// `qa` / `space` / `obj`
    public var kind: String
    public var ref: UUID?
    public var height: Double?
    public init(rid: String, eid: String?, iid: String, after: String?, kind: String, ref: UUID?, height: Double?) {
        self.rid = rid; self.eid = eid; self.iid = iid; self.after = after
        self.kind = kind; self.ref = ref; self.height = height
    }
}

public struct AssetAdd: Equatable, Sendable {
    public var sha256: String
    public var ext: String
    public var bytes: Int
    public var mime: String?
    public var src: String?
    public init(sha256: String, ext: String, bytes: Int, mime: String? = nil, src: String? = nil) {
        self.sha256 = sha256; self.ext = ext; self.bytes = bytes; self.mime = mime; self.src = src
    }
}

public struct PatternNomination: Equatable, Sendable {
    public var patternID: String
    public var rev: Int
    public var rid: String
    public var eid: String?
    public var bids: [String]
    public var sids: [UUID]
    public var oids: [UUID]
    public var bbox: [Double]?
    public init(
        patternID: String, rev: Int, rid: String, eid: String?, bids: [String] = [], sids: [UUID] = [], oids: [UUID] = [],
        bbox: [Double]? = nil
    ) {
        self.patternID = patternID; self.rev = rev; self.rid = rid; self.eid = eid
        self.bids = bids; self.sids = sids; self.oids = oids; self.bbox = bbox
    }
}

// MARK: - 名前

extension OpBody {
    public var name: String {
        switch self {
        case .sheetSet: return "sheet.set"
        case .lapStart: return "lap.start"
        case .regionAdd: return "region.add"
        case .regionSet: return "region.set"
        case .inkAdd: return "ink.add"
        case .inkDel: return "ink.del"
        case .inkXform: return "ink.xform"
        case .inkStyle: return "ink.style"
        case .inkAnchor: return "ink.anchor"
        case .inkTag: return "ink.tag"
        case .objAdd: return "obj.add"
        case .objSet: return "obj.set"
        case .objDel: return "obj.del"
        case .edAdopt: return "ed.adopt"
        case .edOverride: return "ed.override"
        case .edInsert: return "ed.insert"
        case .edUninsert: return "ed.uninsert"
        case .assetAdd: return "asset.add"
        case .patNominate: return "pat.nominate"
        case .undo: return "undo"
        case .redo: return "redo"
        case .pageAdd: return "page.add"
        case .pageMove: return "page.move"
        case .pageDel: return "page.del"
        case .pageSet: return "page.set"
        case .flow(let name, _), .unknown(let name, _), .invalid(let name, _, _): return name
        }
    }

    /// §4.5 の表にある `flow.*` の一覧。ここに無い `flow.…` は未知の op として扱う。
    public static let flowNames: Set<String> = [
        "flow.bind", "flow.unbind", "flow.run.start", "flow.phase", "flow.step", "flow.run.patch", "flow.run.unpatch",
        "flow.run.switch", "flow.run.end", "flow.saved",
    ]
}

// MARK: - JSON との変換

extension Op {
    /// 1 行を読む。JSON として読めないか、封筒（`v`・`id`・`hlc`・`op`）が壊れているときだけ投げる。
    public init(line: Data) throws {
        let value: JSONValue
        do { value = try JSONValue(parsing: line) } catch {
            throw FieldError(path: "", message: "JSON として読めない: \(error)")
        }
        try self.init(json: value, line: line)
    }

    /// - Parameter line: 未知の op を書き戻すための元の行。nil なら値から作る。
    public init(json value: JSONValue, line: Data? = nil) throws(FieldError) {
        var r = try FieldReader(value)
        v = try r.int("v")
        id = try r.string("id")
        let time = try r.string("hlc")
        guard let hlc = HLCTime(time) else { throw FieldError(path: "hlc", message: "時刻の形が違う: \(time)") }
        self.hlc = hlc
        let name = try r.string("op")
        // `undo`・`redo` の `grp` は対象のグループ、`lap.start` の `lap` は始める周回で、どちらも封筒の
        // 同じ名前の項目とぶつかる。1 行に両方は書けないので、ペイロードの意味で読む（NOTES）。
        grp = name == "undo" || name == "redo" ? nil : try r.optionalString("grp")
        lap = name == "lap.start" ? r.rest["lap"]?.intValue : try r.optionalInt("lap")

        func original() throws(FieldError) -> Data {
            if let line { return line }
            do { return try value.serialized() } catch { throw FieldError(path: "", message: "\(error)") }
        }
        guard v == Op.currentVersion else {
            body = .unknown(name: name, line: try original())
            extra = JSONObject()
            return
        }
        do {
            if let known = try OpBody(name: name, reader: &r) {
                body = known
                extra = r.rest
            } else {
                body = .unknown(name: name, line: try original())
                extra = JSONObject()
            }
        } catch {
            body = .invalid(name: name, line: try original(), error: error)
            extra = JSONObject()
        }
    }

    public var json: JSONValue {
        if case .unknown(_, let line) = body, let value = try? JSONValue(parsing: line) { return value }
        if case .invalid(_, let line, _) = body, let value = try? JSONValue(parsing: line) { return value }
        var o: JSONObject = ["v": JSONValue(v), "id": .string(id), "hlc": .string(hlc.description)]
        o.put("grp", grp.map(JSONValue.string))
        o.put("lap", lap.map { JSONValue($0) })
        o["op"] = .string(body.name)
        body.write(to: &o)
        o.appendMissing(from: extra)
        return .object(o)
    }

    /// 1 行の JSON（改行は含まない）。未知の op は読んだときのバイト列をそのまま返す。
    public func line() throws(JSONError) -> Data {
        switch body {
        case .unknown(_, let line), .invalid(_, let line, _): return line
        default: return try json.serialized()
        }
    }
}

extension OpBody {
    /// ペイロードを、封筒と同じ階層に書く。
    func write(to o: inout JSONObject) {
        func ids(_ list: [UUID]) -> JSONValue { .array(list.map { .string($0.rsString) }) }
        func numbers(_ list: [Double]) -> JSONValue { .array(list.map(JSONValue.double)) }
        switch self {
        case let .sheetSet(path, value):
            o["path"] = .string(path)
            o["value"] = value
        case let .lapStart(lap, kind):
            o["lap"] = JSONValue(lap)
            o["kind"] = .string(kind)
        case .regionAdd(let r):
            o["rid"] = .string(r.rid)
            o["kind"] = .string(r.kind)
            o.put("chapter_id", r.chapterID.map(JSONValue.string))
            o.put("title", r.title.map(JSONValue.string))
            o["order"] = .string(r.order)
        case let .regionSet(rid, path, value):
            o["rid"] = .string(rid)
            o["path"] = .string(path)
            o["value"] = value
        case .inkAdd(let ink):
            o["sid"] = .string(ink.sid.rsString)
            o["chunk"] = .string(ink.chunk)
            o["rid"] = .string(ink.rid)
            o["anchor"] = ink.anchor.json
            o["tags"] = JSONValue(strings: ink.tags)
        case .inkDel(let sids):
            o["sids"] = ids(sids)
        case .inkXform(let items):
            o["items"] = .array(
                items.map { ["sid": .string($0.sid.rsString), "m": numbers([$0.m.a, $0.m.b, $0.m.c, $0.m.d])] })
        case let .inkStyle(sids, color, inkType):
            o["sids"] = ids(sids)
            o.put("color", color.map(numbers))
            o.put("ink_type", inkType.map(JSONValue.string))
        case .inkAnchor(let items):
            o["items"] = .array(items.map { ["sid": .string($0.sid.rsString), "anchor": $0.anchor.json] })
        case let .inkTag(sids, add, remove, shape):
            o["sids"] = ids(sids)
            o["add"] = JSONValue(strings: add)
            o["remove"] = JSONValue(strings: remove)
            o.put("shape", shape)
        case .objAdd(let obj):
            o["oid"] = .string(obj.oid.rsString)
            o["kind"] = .string(obj.kind)
            o["rid"] = .string(obj.rid)
            o["anchor"] = obj.anchor.json
            o["size"] = numbers(obj.size)
            o["z"] = .string(obj.z)
            o["props"] = .object(obj.props)
        case let .objSet(oid, set):
            o["oid"] = .string(oid.rsString)
            o["set"] = .object(set)
        case .objDel(let oid):
            o["oid"] = .string(oid.rsString)
        case let .edAdopt(rid, eid, prev):
            o["rid"] = .string(rid)
            o["eid"] = .string(eid)
            o.put("prev", prev.map(JSONValue.string))
        case let .edOverride(eid, bid, set):
            o["eid"] = .string(eid)
            o["bid"] = .string(bid)
            o["set"] = .object(set)
        case .edInsert(let ins):
            o["rid"] = .string(ins.rid)
            o.put("eid", ins.eid.map(JSONValue.string))
            o["iid"] = .string(ins.iid)
            o.put("after", ins.after.map(JSONValue.string))
            var item: JSONObject = ["kind": .string(ins.kind)]
            item.put("ref", ins.ref.map { .string($0.rsString) })
            item.put("h", ins.height.map(JSONValue.double))
            o["item"] = .object(item)
        case let .edUninsert(rid, iid):
            o["rid"] = .string(rid)
            o["iid"] = .string(iid)
        case .assetAdd(let a):
            o["sha256"] = .string(a.sha256)
            o["ext"] = .string(a.ext)
            o["bytes"] = JSONValue(a.bytes)
            o.put("mime", a.mime.map(JSONValue.string))
            o.put("src", a.src.map(JSONValue.string))
        case .patNominate(let n):
            o["pattern_id"] = .string(n.patternID)
            o["rev"] = JSONValue(n.rev)
            o["rid"] = .string(n.rid)
            o.put("eid", n.eid.map(JSONValue.string))
            o["bids"] = JSONValue(strings: n.bids)
            o["sids"] = ids(n.sids)
            o["oids"] = ids(n.oids)
            o.put("bbox", n.bbox.map(numbers))
        case .undo(let grp), .redo(let grp):
            o["grp"] = .string(grp)
        case .pageAdd(let pid, let fields), .pageMove(let pid, let fields):
            o["pid"] = .string(pid)
            o.appendMissing(from: fields)
        case .pageDel(let pid):
            o["pid"] = .string(pid)
        case let .pageSet(pid, path, value):
            o["pid"] = .string(pid)
            o["path"] = .string(path)
            o["value"] = value
        case .flow(_, let payload):
            o.appendMissing(from: payload)
        case .unknown, .invalid:
            break
        }
    }

    /// 知らない名前なら nil。
    init?(name: String, reader r: inout FieldReader) throws(FieldError) {
        switch name {
        case "sheet.set":
            self = .sheetSet(path: try r.string("path"), value: try r.required("value"))
        case "lap.start":
            self = .lapStart(lap: try r.int("lap"), kind: try r.string("kind"))
        case "region.add":
            self = .regionAdd(
                RegionAdd(
                    rid: try r.string("rid"), kind: try r.string("kind"), chapterID: try r.optionalString("chapter_id"),
                    title: try r.optionalString("title"), order: try r.string("order")))
        case "region.set":
            self = .regionSet(rid: try r.string("rid"), path: try r.string("path"), value: try r.required("value"))
        case "ink.add":
            self = .inkAdd(
                InkAdd(
                    sid: try r.uuid("sid"), chunk: try r.string("chunk"), rid: try r.string("rid"),
                    anchor: try Anchor(json: try r.required("anchor")), tags: try r.strings("tags")))
        case "ink.del":
            self = .inkDel(sids: try r.uuids("sids"))
        case "ink.xform":
            var items: [StrokeTransform] = []
            for (i, item) in try r.array("items").enumerated() {
                var e = try FieldReader(item, at: "items[\(i)]")
                let sid = try e.uuid("sid")
                let m = try e.doubles("m", count: 4)
                items.append(StrokeTransform(sid: sid, m: Linear2D(m[0], m[1], m[2], m[3])))
            }
            self = .inkXform(items: items)
        case "ink.style":
            self = .inkStyle(
                sids: try r.uuids("sids"), color: try r.optionalDoubles("color", count: 4),
                inkType: try r.optionalString("ink_type"))
        case "ink.anchor":
            var items: [StrokeAnchor] = []
            for (i, item) in try r.array("items").enumerated() {
                var e = try FieldReader(item, at: "items[\(i)]")
                let sid = try e.uuid("sid")
                items.append(StrokeAnchor(sid: sid, anchor: try Anchor(json: try e.required("anchor"), at: "items[\(i)].anchor")))
            }
            self = .inkAnchor(items: items)
        case "ink.tag":
            self = .inkTag(
                sids: try r.uuids("sids"), add: try r.strings("add"), remove: try r.strings("remove"),
                shape: r.optional("shape"))
        case "obj.add":
            self = .objAdd(
                ObjectAdd(
                    oid: try r.uuid("oid"), kind: try r.string("kind"), rid: try r.string("rid"),
                    anchor: try Anchor(json: try r.required("anchor")), size: try r.doubles("size", count: 2),
                    z: try r.string("z"), props: try r.object("props")))
        case "obj.set":
            let oid = try r.uuid("oid")
            let set = try r.object("set")
            if let anchor = set["anchor"] { _ = try Anchor(json: anchor, at: "set.anchor") }
            self = .objSet(oid: oid, set: set)
        case "obj.del":
            self = .objDel(oid: try r.uuid("oid"))
        case "ed.adopt":
            self = .edAdopt(rid: try r.string("rid"), eid: try r.string("eid"), prev: try r.optionalString("prev"))
        case "ed.override":
            self = .edOverride(eid: try r.string("eid"), bid: try r.string("bid"), set: try r.object("set"))
        case "ed.insert":
            let rid = try r.string("rid"), eid = try r.optionalString("eid"), iid = try r.string("iid")
            let after = try r.optionalString("after")
            var item = FieldReader(try r.object("item"), at: "item")
            self = .edInsert(
                EditionInsert(
                    rid: rid, eid: eid, iid: iid, after: after, kind: try item.string("kind"),
                    ref: try item.optionalUUID("ref"), height: try item.optionalDouble("h")))
        case "ed.uninsert":
            self = .edUninsert(rid: try r.string("rid"), iid: try r.string("iid"))
        case "asset.add":
            self = .assetAdd(
                AssetAdd(
                    sha256: try r.string("sha256"), ext: try r.string("ext"), bytes: try r.int("bytes"),
                    mime: try r.optionalString("mime"), src: try r.optionalString("src")))
        case "pat.nominate":
            self = .patNominate(
                PatternNomination(
                    patternID: try r.string("pattern_id"), rev: try r.int("rev"), rid: try r.string("rid"),
                    eid: try r.optionalString("eid"), bids: try r.strings("bids"), sids: try r.uuids("sids"),
                    oids: try r.uuids("oids"), bbox: try r.optionalDoubles("bbox", count: 4)))
        case "undo":
            self = .undo(grp: try r.string("grp"))
        case "redo":
            self = .redo(grp: try r.string("grp"))
        case "page.add", "page.move":
            let pid = try r.string("pid")
            let fields = r.takeRest()
            self = name == "page.add" ? .pageAdd(pid: pid, fields: fields) : .pageMove(pid: pid, fields: fields)
        case "page.del":
            self = .pageDel(pid: try r.string("pid"))
        case "page.set":
            self = .pageSet(pid: try r.string("pid"), path: try r.string("path"), value: try r.required("value"))
        case _ where Self.flowNames.contains(name):
            self = .flow(name: name, payload: r.takeRest())
        default:
            return nil
        }
    }
}
