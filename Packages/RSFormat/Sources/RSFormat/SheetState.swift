import Foundation

/// 操作ログを再生して得るシートの状態（§4.16）。
///
/// 中身は「項目ごとの値と、それを書いた時刻」の集まりで、どの規則も届いた順番に依存しない。
/// 無効にしたグループの値も持ったままなので、undo・redo で全体を再生し直すことは無い。
public struct SheetState: Sendable {
    var groups = GroupTable()
    var sheetFields = FieldSet()
    var lapStarts: [Int: History<String>] = [:]
    var regionTracks: [String: RegionTrack] = [:]
    var strokeTracks: [UUID: StrokeTrack] = [:]
    var objectTracks: [UUID: ObjectTrack] = [:]
    var adoptions: [String: History<Adoption>] = [:]
    var overrideTracks: [String: [String: History<JSONObject>]] = [:]
    var insertTracks: [String: [String: InsertTrack]] = [:]
    var assetTracks: [String: History<AssetAdd>] = [:]
    var nominationTracks: [String: History<PatternNomination>] = [:]
    var pageTracks: [String: PageTrack] = [:]
    var flowTrack = History<Op>()
    var unknownTrack = History<Op>()
    var invalidTrack = History<Op>()

    /// 知っている中でいちばん新しい時刻。`HLC` の `last` に渡す。
    public internal(set) var latestHLC: HLCTime?

    public init() {}

    struct Adoption: Sendable {
        var eid: String
        var prev: String?
    }
    struct RegionTrack: Sendable {
        var adds = History<RegionAdd>()
        var fields = FieldSet()
    }
    struct Birth: Sendable {
        var chunk: String
        var rid: String
        var lap: Int?
    }
    struct AnchorTrack: Sendable {
        let eid: String?
        var history = History<Anchor>()
    }
    struct TagTrack: Sendable {
        let tag: String
        var history = History<Bool>()
    }
    struct StrokeTrack: Sendable {
        var adds = History<Birth>()
        var dels = History<Bool>()
        var transforms = History<Linear2D>()
        var colors = History<[Double]>()
        var inkTypes = History<String>()
        var anchors: [AnchorTrack] = []
        var tags: [TagTrack] = []
        var shapes = History<JSONValue>()
    }
    struct ObjectTrack: Sendable {
        var adds = History<(add: ObjectAdd, lap: Int?)>()
        var dels = History<Bool>()
        var fields = FieldSet()
        var anchors: [AnchorTrack] = []
    }
    struct InsertTrack: Sendable {
        var adds = History<EditionInsert>()
        var dels = History<Bool>()
    }
    struct PageTrack: Sendable {
        var adds = History<JSONObject>()
        var moves = History<JSONObject>()
        var dels = History<Bool>()
        var fields = FieldSet()
    }
}

// MARK: - op の反映

/// 再生（§3.4）。副作用の無い純関数で、同じ op の集まりからは、届いた順番によらず同じ結果になる。
public enum Replay {
    public static func apply(_ state: SheetState, _ ops: [Op]) -> SheetState {
        var next = state
        next.merge(ops)
        return next
    }
}

extension SheetState {
    /// その場で反映する。遅れて届いた古い op も、そのまま足せばよい。
    public mutating func merge(_ ops: [Op]) {
        strokeTracks.reserveCapacity(strokeTracks.count + ops.count / 2)
        for op in ops { merge(op) }
    }

    public mutating func merge(_ op: Op) {
        if latestHLC.map({ $0 < op.hlc }) ?? true { latestHLC = op.hlc }
        let stamp = Stamp(hlc: op.hlc, opID: op.id)
        let g = groups.intern(op.grp)

        switch op.body {
        case let .sheetSet(path, value):
            sheetFields.write(path, value, stamp, g)
        case let .lapStart(lap, kind):
            lapStarts[lap, default: History()].insert(stamp, g, kind)

        case .regionAdd(let add):
            regionTracks[add.rid, default: RegionTrack()].adds.insert(stamp, g, add)
            // 2 台が同じ章のリージョンを同時に作ることがあるので、項目は後勝ちで決める。
            for (path, value) in add.fields { regionTracks[add.rid]!.fields.write(path, value, stamp, g) }
        case let .regionSet(rid, path, value):
            regionTracks[rid, default: RegionTrack()].fields.write(path, value, stamp, g)

        case .inkAdd(let ink):
            strokeTracks[ink.sid, default: StrokeTrack()].add(ink, lap: op.lap, stamp, g)
        case .inkDel(let sids):
            for sid in sids { strokeTracks[sid, default: StrokeTrack()].dels.insert(stamp, g, true) }
        case .inkXform(let items):
            for item in items { strokeTracks[item.sid, default: StrokeTrack()].transforms.insert(stamp, g, item.m) }
        case let .inkStyle(sids, color, inkType):
            for sid in sids {
                if let color { strokeTracks[sid, default: StrokeTrack()].colors.insert(stamp, g, color) }
                if let inkType { strokeTracks[sid, default: StrokeTrack()].inkTypes.insert(stamp, g, inkType) }
            }
        case .inkAnchor(let items):
            for item in items {
                Self.write(item.anchor, to: &strokeTracks[item.sid, default: StrokeTrack()].anchors, stamp, g)
            }
        case let .inkTag(sids, add, remove, shape):
            for sid in sids {
                strokeTracks[sid, default: StrokeTrack()].tag(add: add, remove: remove, stamp, g)
                if let shape { strokeTracks[sid]!.shapes.insert(stamp, g, shape) }
            }

        case .objAdd(let add):
            objectTracks[add.oid, default: ObjectTrack()].add(add, lap: op.lap, stamp, g)
        case let .objSet(oid, set):
            for member in set.members {
                if member.key == "anchor" {
                    // 読むときに検査済み
                    guard let anchor = try? Anchor(json: member.value) else { continue }
                    Self.write(anchor, to: &objectTracks[oid, default: ObjectTrack()].anchors, stamp, g)
                } else {
                    objectTracks[oid, default: ObjectTrack()].fields.write(member.key, member.value, stamp, g)
                }
            }
        case .objDel(let oid):
            objectTracks[oid, default: ObjectTrack()].dels.insert(stamp, g, true)

        case let .edAdopt(rid, eid, prev):
            adoptions[rid, default: History()].insert(stamp, g, Adoption(eid: eid, prev: prev))
        case let .edOverride(eid, bid, set):
            overrideTracks[eid, default: [:]][bid, default: History()].insert(stamp, g, set)
        case .edInsert(let insert):
            insertTracks[insert.rid, default: [:]][insert.iid, default: InsertTrack()].adds.insert(stamp, g, insert)
        case let .edUninsert(rid, iid):
            insertTracks[rid, default: [:]][iid, default: InsertTrack()].dels.insert(stamp, g, true)

        case .assetAdd(let asset):
            assetTracks[asset.sha256, default: History()].insert(stamp, g, asset)
        case .patNominate(let nomination):
            nominationTracks[nomination.patternID, default: History()].insert(stamp, g, nomination)

        case .undo(let grp):
            groups.toggle(grp, enabled: false, stamp)
        case .redo(let grp):
            groups.toggle(grp, enabled: true, stamp)

        case let .pageAdd(pid, fields):
            pageTracks[pid, default: PageTrack()].adds.insert(stamp, g, fields)
        case let .pageMove(pid, fields):
            pageTracks[pid, default: PageTrack()].moves.insert(stamp, g, fields)
        case .pageDel(let pid):
            pageTracks[pid, default: PageTrack()].dels.insert(stamp, g, true)
        case let .pageSet(pid, path, value):
            pageTracks[pid, default: PageTrack()].fields.write(path, value, stamp, g)

        case .flow:
            flowTrack.insert(stamp, g, op)
        case .unknown:
            unknownTrack.insert(stamp, g, op)
        case .invalid:
            invalidTrack.insert(stamp, g, op)
        }
    }

    static func write(_ anchor: Anchor, to tracks: inout [AnchorTrack], _ stamp: Stamp, _ g: Int32) {
        let eid = anchor.eid
        if let i = tracks.firstIndex(where: { $0.eid == eid }) {
            tracks[i].history.insert(stamp, g, anchor)
        } else {
            var track = AnchorTrack(eid: eid)
            track.history.insert(stamp, g, anchor)
            tracks.append(track)
        }
    }
}

extension RegionAdd {
    fileprivate var fields: [(String, JSONValue)] {
        var out: [(String, JSONValue)] = [("kind", .string(kind)), ("order", .string(order))]
        if let chapterID { out.append(("chapter_id", .string(chapterID))) }
        if let title { out.append(("title", .string(title))) }
        return out
    }
}

extension SheetState.StrokeTrack {
    fileprivate mutating func add(_ ink: InkAdd, lap: Int?, _ stamp: Stamp, _ g: Int32) {
        adds.insert(stamp, g, .init(chunk: ink.chunk, rid: ink.rid, lap: lap))
        SheetState.write(ink.anchor, to: &anchors, stamp, g)
        tag(add: ink.tags, remove: [], stamp, g)
    }

    fileprivate mutating func tag(add: [String], remove: [String], _ stamp: Stamp, _ g: Int32) {
        for (names, value) in [(add, true), (remove, false)] {
            for name in names {
                if let i = tags.firstIndex(where: { $0.tag == name }) {
                    tags[i].history.insert(stamp, g, value)
                } else {
                    var track = SheetState.TagTrack(tag: name)
                    track.history.insert(stamp, g, value)
                    tags.append(track)
                }
            }
        }
    }
}

extension SheetState.ObjectTrack {
    fileprivate mutating func add(_ add: ObjectAdd, lap: Int?, _ stamp: Stamp, _ g: Int32) {
        adds.insert(stamp, g, (add, lap))
        SheetState.write(add.anchor, to: &anchors, stamp, g)
        fields.write("size", .array(add.size.map(JSONValue.double)), stamp, g)
        fields.write("z", .string(add.z), stamp, g)
        fields.write("props", .object(add.props), stamp, g)
    }
}

// MARK: - 読む（どれも読み取り専用）

/// 版ごとに残っているアンカー。
public struct AnchorVersion: Equatable, Sendable {
    /// 無ければ「版なし」
    public var eid: String?
    public var anchor: Anchor
    public var hlc: HLCTime
    var stamp: Stamp

    public static func == (a: AnchorVersion, b: AnchorVersion) -> Bool { a.stamp == b.stamp && a.anchor == b.anchor }
}

public struct Lap: Equatable, Sendable {
    public var number: Int
    /// pass / deepen / reharvest
    public var kind: String
    public var startedAt: HLCTime
}

public struct Region: Equatable, Sendable {
    public var rid: String
    public var kind: String
    public var chapterID: String?
    public var title: String?
    public var order: String
    public var isHidden: Bool
    /// リージョンの現在の版。無ければ素材だけの段。
    public var currentEdition: String?
    /// `region.set` で書かれた項目を含む、すべての項目。
    public var fields: JSONObject
}

public struct Stroke: Equatable, Sendable {
    public var sid: UUID
    public var chunk: String
    /// 書いたときのリージョン。今のリージョンは `effectiveAnchor(ofStroke:)` で決まる。
    public var bornRegion: String
    public var lap: Int?
    public var createdAt: HLCTime
    /// `ink.xform` の値。無ければ inkc の `xf` を使う。
    public var transform: Linear2D?
    /// `ink.style` の値。無ければ inkc の色を使う。
    public var color: [Double]?
    public var inkType: String?
    public var tags: Set<String>
    public var shape: JSONValue?
    /// 新しい順
    public var anchors: [AnchorVersion]
}

public struct SheetObject: Equatable, Sendable {
    public var oid: UUID
    public var kind: String
    public var bornRegion: String
    public var lap: Int?
    public var createdAt: HLCTime
    public var size: [Double]
    public var z: String
    public var props: JSONObject
    /// 新しい順
    public var anchors: [AnchorVersion]
}

public struct Nomination: Equatable, Sendable {
    public var nomination: PatternNomination
    /// 指名した行為が undo された（型は `withdrawn` になる。§7.4）。
    public var isWithdrawn: Bool
}

public struct Page: Equatable, Sendable {
    public var pid: String
    public var fields: JSONObject
    /// 最後の `page.move` の中身。
    public var move: JSONObject?
}

extension SheetState {
    /// 知らない op を含むシートは読み取り専用で開く（§4.5）。
    public var isReadOnly: Bool { !unknownTrack.isEmpty }
    public var unknownOpNames: Set<String> { Set(unknownTrack.entries.map(\.value.body.name)) }

    /// 名前は知っているが中身が壊れていて、反映しなかった op。
    public var invalidOps: [Op] { invalidTrack.entries.map(\.value) }

    public var disabledGroups: [String] { groups.disabledNames }
    public func isEnabled(group: String) -> Bool { groups.isEnabled(group) }

    /// `sheet.set` で書かれた項目（書名、`book_type` など）。
    public var fields: JSONObject { sheetFields.resolved(groups) }

    // 周回

    public var laps: [Lap] {
        lapStarts.compactMap { number, history in
            history.latest(groups).map { Lap(number: number, kind: $0.value, startedAt: $0.stamp.hlc) }
        }.sorted { $0.number < $1.number }
    }
    /// 最大の lap が現在の周回。まだ始まっていなければ nil。
    public var currentLap: Lap? { laps.last }

    // リージョンと版

    public func region(_ rid: String) -> Region? {
        guard let track = regionTracks[rid], track.adds.hasEnabled(groups) else { return nil }
        let fields = track.fields.resolved(groups)
        return Region(
            rid: rid, kind: fields["kind"]?.stringValue ?? "", chapterID: fields["chapter_id"]?.stringValue,
            title: fields["title"]?.stringValue, order: fields["order"]?.stringValue ?? "",
            isHidden: fields["hidden"]?.boolValue ?? false, currentEdition: currentEdition(of: rid), fields: fields)
    }

    /// 並び順（分数インデックス、同じなら rid）。隠したものも含む。
    public var regions: [Region] {
        regionTracks.keys.compactMap(region).sorted {
            $0.order != $1.order ? utf8Less($0.order, $1.order) : utf8Less($0.rid, $1.rid)
        }
    }

    public func currentEdition(of rid: String) -> String? { adoptions[rid]?.latestAdoption(groups)?.value.eid }

    /// 現在の版を採用した記録。採用を undo すれば、前の採用に戻る。
    public func currentAdoption(of rid: String) -> (eid: String, previous: String?, adoptedAt: HLCTime)? {
        adoptions[rid]?.latestAdoption(groups).map { ($0.value.eid, $0.value.prev, $0.stamp.hlc) }
    }
}

extension History where Value == SheetState.Adoption {
    /// 取り込みの自動初版は土台なので、同期が遅れて時刻だけ新しくなっても清書を隠さない。
    /// ユーザーが履歴から初版へ戻した採用は automatic ではないので、ふつうに後勝ちになる。
    func latestAdoption(_ groups: GroupTable) -> Entry? {
        let enabled = entries.filter { groups.isEnabled($0.group) }
        guard let latest = enabled.last else { return nil }
        guard isAutomaticOriginal(latest, groups: groups) else { return latest }
        return enabled.reversed().first { !isAutomaticOriginal($0, groups: groups) } ?? latest
    }

    private func isAutomaticOriginal(_ entry: Entry, groups: GroupTable) -> Bool {
        guard EditionMeta.isOriginalID(entry.value.eid), let name = groups.name(entry.group) else { return false }
        return ScopedID(name)?.kind == .automaticGroup
    }
}

extension SheetState {
    /// その版の微調整（`bid` ごと）。
    public func overrides(of eid: String) -> [String: JSONObject] {
        (overrideTracks[eid] ?? [:]).compactMapValues { $0.latest(groups)?.value }
    }

    /// リージョンの現在の版への差し込み。中身のオブジェクトが無くなったものは含まない（§4.17）。
    public func inserts(in rid: String) -> [EditionInsert] {
        let current = currentEdition(of: rid)
        return (insertTracks[rid] ?? [:]).values.compactMap { track -> History<EditionInsert>.Entry? in
            guard let entry = track.adds.latest(groups), !track.dels.hasEnabled(groups), entry.value.eid == current else { return nil }
            if let ref = entry.value.ref, !isObjectAlive(ref) { return nil }
            return entry
        }
        .sorted { $0.stamp < $1.stamp }
        .map(\.value)
    }

    // ストローク

    public func stroke(_ sid: UUID) -> Stroke? { strokeTracks[sid].flatMap { resolve(sid, $0) } }

    /// 生きているストローク（書いた順）。
    public var strokes: [Stroke] {
        strokeTracks.compactMap { resolve($0.key, $0.value) }.sorted { $0.createdAt < $1.createdAt }
    }

    public var strokeIDs: Set<UUID> { Set(strokeTracks.lazy.filter { self.isAlive($0.value) }.map(\.key)) }

    private func isAlive(_ track: StrokeTrack) -> Bool {
        track.adds.hasEnabled(groups) && !track.dels.hasEnabled(groups)
    }

    private func resolve(_ sid: UUID, _ track: StrokeTrack) -> Stroke? {
        guard let birth = track.adds.latest(groups), !track.dels.hasEnabled(groups) else { return nil }
        return Stroke(
            sid: sid, chunk: birth.value.chunk, bornRegion: birth.value.rid, lap: birth.value.lap, createdAt: birth.stamp.hlc,
            transform: track.transforms.latest(groups)?.value, color: track.colors.latest(groups)?.value,
            inkType: track.inkTypes.latest(groups)?.value,
            tags: Set(track.tags.filter { $0.history.latest(groups)?.value == true }.map(\.tag)),
            shape: track.shapes.latest(groups)?.value, anchors: versions(track.anchors))
    }

    func versions(_ tracks: [AnchorTrack]) -> [AnchorVersion] {
        tracks.compactMap { track in
            track.history.latest(groups).map {
                AnchorVersion(eid: track.eid, anchor: $0.value, hlc: $0.stamp.hlc, stamp: $0.stamp)
            }
        }.sorted { $1.stamp < $0.stamp }
    }

    // オブジェクト

    public func object(_ oid: UUID) -> SheetObject? { objectTracks[oid].flatMap { resolve(oid, $0) } }

    /// 生きているオブジェクト（作った順）。
    public var objects: [SheetObject] {
        objectTracks.compactMap { resolve($0.key, $0.value) }.sorted { $0.createdAt < $1.createdAt }
    }

    public func isObjectAlive(_ oid: UUID) -> Bool {
        objectTracks[oid].map { $0.adds.hasEnabled(groups) && !$0.dels.hasEnabled(groups) } ?? false
    }

    private func resolve(_ oid: UUID, _ track: ObjectTrack) -> SheetObject? {
        guard let birth = track.adds.latest(groups), !track.dels.hasEnabled(groups) else { return nil }
        let fields = track.fields.resolved(groups)
        return SheetObject(
            oid: oid, kind: birth.value.add.kind, bornRegion: birth.value.add.rid, lap: birth.value.lap,
            createdAt: birth.stamp.hlc, size: fields["size"]?.arrayValue?.compactMap(\.doubleValue) ?? birth.value.add.size,
            z: fields["z"]?.stringValue ?? birth.value.add.z, props: fields["props"]?.objectValue ?? JSONObject(),
            anchors: versions(track.anchors))
    }

    /// テキストの `smd` が、短い間に別々のデバイスから書き換えられていたら、負けた方の内容を返す（§4.16 の「競合」）。
    public func textConflict(of oid: UUID, within milliseconds: Int64 = 10_000) -> String? {
        guard let entries = objectTracks[oid]?.fields.tracks.first(where: { $0.path == "props.smd" })?.history.entries else {
            return nil
        }
        let live = entries.filter { groups.isEnabled($0.group) }
        guard let winner = live.last else { return nil }
        return live.last {
            $0.stamp.hlc.device != winner.stamp.hlc.device
                && winner.stamp.hlc.wallMS - $0.stamp.hlc.wallMS <= milliseconds && $0.value != winner.value
        }?.value.stringValue
    }

    // そのほか

    public var assets: [AssetAdd] {
        assetTracks.values.compactMap { $0.latest(groups)?.value }.sorted { utf8Less($0.sha256, $1.sha256) }
    }

    public var nominations: [Nomination] {
        nominationTracks.values.compactMap { history in
            guard let entry = history.latest(groups) ?? history.entries.last else { return nil }
            return Nomination(nomination: entry.value, isWithdrawn: !groups.isEnabled(entry.group))
        }.sorted { utf8Less($0.nomination.patternID, $1.nomination.patternID) }
    }

    /// PDF 文書のページ（pid 順）。表示の並びはここでは決めない（NOTES の要判断）。
    public var pages: [Page] {
        pageTracks.compactMap { pid, track -> Page? in
            guard let add = track.adds.latest(groups), !track.dels.hasEnabled(groups) else { return nil }
            var fields = add.value
            for member in track.fields.resolved(groups).members { fields[member.key] = member.value }
            return Page(pid: pid, fields: fields, move: track.moves.latest(groups)?.value)
        }.sorted { utf8Less($0.pid, $1.pid) }
    }

    /// 有効な `flow.*` の op（時刻順）。`flow.step` は実行の記録なので、undo の影響を受けない（§15.4.6）。
    public var flowOps: [Op] {
        flowTrack.entries.filter { groups.isEnabled($0.group) || $0.value.body.name == "flow.step" }.map(\.value)
    }
}
