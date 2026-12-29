import Foundation

/// 値を書いた op の位置。HLC で決まり、同じ HLC が万一重なったら op の `id` で決める。
public struct Stamp: Hashable, Sendable {
    public let hlc: HLCTime
    public let opID: String
    public init(hlc: HLCTime, opID: String) { self.hlc = hlc; self.opID = opID }
}

extension Stamp: Comparable {
    public static func < (a: Stamp, b: Stamp) -> Bool {
        if a.hlc != b.hlc { return a.hlc < b.hlc }
        return utf8Less(a.opID, b.opID)
    }
}

/// 1 つの項目に書かれた値の履歴。
///
/// 今の値だけでなく全部の値を時刻順に持つ。undo は「そのグループの値を飛ばして、次に新しい値を使う」だけで済み、
/// 古い op が遅れて届いても、正しい場所に入れるだけで済む（§4.16・§4.17）。
struct History<Value: Sendable>: Sendable {
    struct Entry: Sendable {
        let stamp: Stamp
        /// `GroupTable` の番号
        let group: Int32
        let value: Value
    }
    private(set) var entries: [Entry] = []

    var isEmpty: Bool { entries.isEmpty }

    /// 同じ op を 2 度入れても変わらない（iCloud の競合コピーや、読み直しに備える）。
    mutating func insert(_ stamp: Stamp, _ group: Int32, _ value: Value) {
        guard let last = entries.last, !(last.stamp < stamp) else {
            entries.append(Entry(stamp: stamp, group: group, value: value))
            return
        }
        var low = 0
        var high = entries.count
        while low < high {
            let mid = (low + high) / 2
            if entries[mid].stamp < stamp { low = mid + 1 } else { high = mid }
        }
        if entries[low].stamp == stamp { return }
        entries.insert(Entry(stamp: stamp, group: group, value: value), at: low)
    }

    /// 有効なグループが書いた中で、いちばん新しいもの。
    func latest(_ groups: GroupTable) -> Entry? {
        entries.last { groups.isEnabled($0.group) }
    }

    func hasEnabled(_ groups: GroupTable) -> Bool {
        entries.contains { groups.isEnabled($0.group) }
    }
}

/// undo グループの表。有効・無効は、グループごとに `undo`・`redo` の後勝ちで決まる。
struct GroupTable: Sendable {
    /// グループを持たない op
    static let none: Int32 = -1

    private var indexes: [String: Int32] = [:]
    private(set) var names: [String] = []
    /// `true` が有効（redo）、`false` が無効（undo）
    private(set) var toggles: [Int32: History<Bool>] = [:]
    private var enabled: [Bool] = []

    mutating func intern(_ name: String?) -> Int32 {
        guard let name else { return Self.none }
        if let index = indexes[name] { return index }
        let index = Int32(names.count)
        indexes[name] = index
        names.append(name)
        enabled.append(true)
        return index
    }

    mutating func toggle(_ name: String, enabled value: Bool, _ stamp: Stamp) {
        let index = intern(name)
        toggles[index, default: History()].insert(stamp, Self.none, value)
        enabled[Int(index)] = toggles[index]!.entries.last!.value
    }

    @inline(__always)
    func isEnabled(_ index: Int32) -> Bool { index < 0 || enabled[Int(index)] }

    func isEnabled(_ name: String) -> Bool { indexes[name].map { isEnabled($0) } ?? true }

    func name(_ index: Int32) -> String? { index < 0 ? nil : names[Int(index)] }

    var disabledNames: [String] {
        toggles.keys.filter { !isEnabled($0) }.map { names[Int($0)] }.sorted(by: utf8Less)
    }
}

/// パスごとに後勝ちで決まる項目の集まり（`sheet.set`・`region.set`・`obj.set`）。
struct FieldSet: Sendable {
    struct Track: Sendable {
        let path: String
        var history = History<JSONValue>()
    }
    private(set) var tracks: [Track] = []

    mutating func write(_ path: String, _ value: JSONValue, _ stamp: Stamp, _ group: Int32) {
        if let i = tracks.firstIndex(where: { $0.path == path }) {
            tracks[i].history.insert(stamp, group, value)
        } else {
            var track = Track(path: path)
            track.history.insert(stamp, group, value)
            tracks.append(track)
        }
    }

    /// パスごとの勝った値を、書いた順に並べたもの。
    func winners(_ groups: GroupTable) -> [(path: String, entry: History<JSONValue>.Entry)] {
        tracks.compactMap { track in track.history.latest(groups).map { (track.path, $0) } }
            .sorted { a, b in
                if a.entry.stamp != b.entry.stamp { return a.entry.stamp < b.entry.stamp }
                // 1 つの op が親と子のパスを両方書いたときは、親を先に当てる。
                let (da, db) = (a.path.count { $0 == "." }, b.path.count { $0 == "." })
                return da != db ? da < db : utf8Less(a.path, b.path)
            }
    }

    /// 勝った値を書いた順に当てて 1 つのオブジェクトにする。`props` を丸ごと書いた後の `props.a.state` のように、
    /// 親子のパスが混ざっていても、全部の op を時刻順に当てたのと同じ結果になる。
    func resolved(_ groups: GroupTable) -> JSONObject {
        var root = JSONObject()
        for (path, entry) in winners(groups) {
            Self.set(&root, path.split(separator: ".", omittingEmptySubsequences: false)[...], entry.value)
        }
        return root
    }

    /// 途中が無ければオブジェクトを作る。途中が配列や文字列なら、その書き込みは当てない。
    private static func set(_ object: inout JSONObject, _ path: ArraySlice<Substring>, _ value: JSONValue) {
        let key = String(path[path.startIndex])
        let rest = path.dropFirst()
        if rest.isEmpty {
            object[key] = value
            return
        }
        switch object[key] {
        case .none, .some(.null):
            var child = JSONObject()
            set(&child, rest, value)
            object[key] = .object(child)
        case .some(.object(var child)):
            set(&child, rest, value)
            object[key] = .object(child)
        default:
            return
        }
    }
}
