import Foundation

/// 再生のチェックポイント `snapshots/<device_id>/<hlc>.json`（rs-snapshot/1。§4.16）。
///
/// 再生を速くするための派生ファイルで、ログを畳んだり消したりはしない。
///
/// `state` の中身は、DESIGN.md では「項目ごとの値と HLC」とだけ決まっている。ここでは、項目ごとの勝った値を、
/// それを書いた op の形（`id`・`hlc`・`grp` 付き）で `state.ops` に並べる。読み手は、ふつうの op と同じ手順で戻せる。
public struct Snapshot: Equatable, Sendable {
    public static let format = "rs-snapshot/1"

    public struct Position: Equatable, Sendable {
        /// 反映した行の数
        public var lines: Int
        /// 反映した中でいちばん大きいグループの番号（`g<番号>`）
        public var groupMax: Int
        public init(lines: Int, groupMax: Int) { self.lines = lines; self.groupMax = groupMax }
    }

    /// セグメント（`<device_id>/<session_id>`）ごとの、反映した位置。
    public var upto: [String: Position]
    public var disabled: [String]
    public var ops: [Op]

    public init(state: SheetState, upto: [String: Position]) {
        self.upto = upto
        disabled = state.disabledGroups
        ops = state.compactedOps()
    }

    public func restore() -> SheetState { Replay.apply(SheetState(), ops) }

    /// `upto` より後の op と合わせて使えるか。
    ///
    /// `upto` までに始まったグループを後から undo・redo していると、戻す先の古い値はログにしか無いので使えない。
    public func isUsable(with laterOps: [Op]) -> Bool {
        laterOps.allSatisfy { op in
            let target: String
            switch op.body {
            case .undo(let grp), .redo(let grp): target = grp
            default: return true
            }
            guard let id = ScopedID(target) else { return false }
            guard let position = upto[id.segment] else { return true }
            return id.kind == .userGroup && id.number > position.groupMax
        }
    }

    public func encoded() throws -> Data {
        var positions = JSONObject()
        for (segment, p) in upto.sorted(by: { utf8Less($0.key, $1.key) }) {
            positions[segment] = ["lines": JSONValue(p.lines), "grp_max": JSONValue(p.groupMax)]
        }
        let root: JSONValue = [
            "format": .string(Self.format), "upto": .object(positions), "disabled": JSONValue(strings: disabled),
            "state": ["ops": .array(ops.map(\.json))],
        ]
        return try root.serialized()
    }

    public init(decoding data: Data) throws {
        var r = try FieldReader(try JSONValue(parsing: data))
        let format = try r.string("format")
        guard format == Self.format else { throw FieldError(path: "format", message: "知らない形式: \(format)") }
        upto = [:]
        for member in try r.object("upto").members {
            var p = try FieldReader(member.value, at: "upto." + member.key)
            upto[member.key] = Position(lines: try p.int("lines"), groupMax: try p.int("grp_max"))
        }
        disabled = try r.strings("disabled")
        var state = FieldReader(try r.object("state"), at: "state")
        ops = []
        for item in try state.array("ops") { ops.append(try Op(json: item)) }
    }
}

extension SheetState {
    /// いまの状態を再現するのに足りる最小の op。項目ごとの勝った値だけを残し、時刻順に並べる。
    public func compactedOps() -> [Op] {
        var out: [Op] = []

        func emit<V>(_ entry: History<V>.Entry?, lap: Int? = nil, _ body: (V) -> OpBody) {
            guard let entry else { return }
            out.append(
                Op(id: entry.stamp.opID, hlc: entry.stamp.hlc, grp: groups.name(entry.group), lap: lap, body: body(entry.value)))
        }
        func emit(_ fields: FieldSet, except base: Stamp?, _ body: (String, JSONValue) -> OpBody) {
            for (path, entry) in fields.winners(groups) where entry.stamp != base { emit(entry) { body(path, $0) } }
        }
        func emit(_ tracks: [AnchorTrack], except base: Stamp?, _ body: (Anchor) -> OpBody) {
            for track in tracks {
                if let entry = track.history.latest(groups), entry.stamp != base { emit(entry, body) }
            }
        }

        for (index, history) in groups.toggles {
            let grp = groups.names[Int(index)]
            emit(history.entries.last) { $0 ? .redo(grp: grp) : .undo(grp: grp) }
        }
        emit(sheetFields, except: nil) { .sheetSet(path: $0, value: $1) }
        for (lap, history) in lapStarts {
            emit(history.latest(groups), lap: lap) { .lapStart(lap: lap, kind: $0) }
        }
        for (rid, track) in regionTracks {
            let add = track.adds.latest(groups)
            emit(add) { .regionAdd($0) }
            emit(track.fields, except: add?.stamp) { .regionSet(rid: rid, path: $0, value: $1) }
        }

        for (sid, track) in strokeTracks {
            if let del = track.dels.latest(groups) {
                emit(del) { _ in .inkDel(sids: [sid]) }
                continue
            }
            let birth = track.adds.latest(groups)
            let tags = track.tags.compactMap { tag in tag.history.latest(groups).map { (tag.tag, $0) } }
            if let birth, let anchor = track.anchors.lazy.flatMap(\.history.entries).first(where: { $0.stamp == birth.stamp }) {
                let bornTags = tags.filter { $0.1.stamp == birth.stamp }.map(\.0)
                emit(birth, lap: birth.value.lap) {
                    .inkAdd(InkAdd(sid: sid, chunk: $0.chunk, rid: $0.rid, anchor: anchor.value, tags: bornTags))
                }
            }
            emit(track.anchors, except: birth?.stamp) { .inkAnchor(items: [StrokeAnchor(sid: sid, anchor: $0)]) }
            emit(track.transforms.latest(groups)) { .inkXform(items: [StrokeTransform(sid: sid, m: $0)]) }
            emit(track.colors.latest(groups)) { .inkStyle(sids: [sid], color: $0, inkType: nil) }
            emit(track.inkTypes.latest(groups)) { .inkStyle(sids: [sid], color: nil, inkType: $0) }
            for (tag, entry) in tags where entry.stamp != birth?.stamp {
                emit(entry) { .inkTag(sids: [sid], add: $0 ? [tag] : [], remove: $0 ? [] : [tag], shape: nil) }
            }
            emit(track.shapes.latest(groups)) { .inkTag(sids: [sid], add: [], remove: [], shape: $0) }
        }

        for (oid, track) in objectTracks {
            if let del = track.dels.latest(groups) {
                emit(del) { _ in .objDel(oid: oid) }
                continue
            }
            let birth = track.adds.latest(groups)
            emit(birth, lap: birth?.value.lap) { .objAdd($0.add) }
            emit(track.fields, except: birth?.stamp) { .objSet(oid: oid, set: JSONObject([($0, $1)])) }
            emit(track.anchors, except: birth?.stamp) { .objSet(oid: oid, set: ["anchor": $0.json]) }
        }

        for (rid, history) in adoptions {
            emit(history.latestAdoption(groups)) { .edAdopt(rid: rid, eid: $0.eid, prev: $0.prev) }
        }
        for (eid, blocks) in overrideTracks {
            for (bid, history) in blocks { emit(history.latest(groups)) { .edOverride(eid: eid, bid: bid, set: $0) } }
        }
        for (rid, inserts) in insertTracks {
            for (iid, track) in inserts {
                emit(track.adds.latest(groups)) { .edInsert($0) }
                emit(track.dels.latest(groups)) { _ in .edUninsert(rid: rid, iid: iid) }
            }
        }
        for history in assetTracks.values { emit(history.latest(groups)) { .assetAdd($0) } }
        // undo された指名も「取り下げた」という情報なので残す。
        for history in nominationTracks.values {
            emit(history.latest(groups) ?? history.entries.last) { .patNominate($0) }
        }
        for (pid, track) in pageTracks {
            emit(track.adds.latest(groups)) { .pageAdd(pid: pid, fields: $0) }
            emit(track.moves.latest(groups)) { .pageMove(pid: pid, fields: $0) }
            emit(track.dels.latest(groups)) { _ in .pageDel(pid: pid) }
            emit(track.fields, except: nil) { .pageSet(pid: pid, path: $0, value: $1) }
        }
        out += flowOps
        out += unknownTrack.entries.map(\.value)
        out += invalidTrack.entries.map(\.value)

        return out.map { (Stamp(hlc: $0.hlc, opID: $0.id), $0) }.sorted { a, b in
            if a.0 != b.0 { return a.0 < b.0 }
            // 1 つの op が複数の項目を書いた場合だけ、中身で順番を決める。
            let (x, y) = ((try? a.1.line()) ?? Data(), (try? b.1.line()) ?? Data())
            return x.lexicographicallyPrecedes(y)
        }.map(\.1)
    }
}

/// 同じ状態か。届いた順番や、無効になった値の履歴の違いは問わない。
extension SheetState: Equatable {
    public static func == (a: SheetState, b: SheetState) -> Bool { a.compactedOps() == b.compactedOps() }
}
