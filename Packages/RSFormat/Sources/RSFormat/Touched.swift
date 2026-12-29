import Foundation

/// ある行為（グループ）が書いた項目。undo・redo の後に、描き直す範囲を絞るために使う（§4.17「速さ」）。
public struct TouchedItems: Equatable, Sendable {
    public var strokes: Set<UUID> = []
    public var objects: Set<UUID> = []
    /// 項目・版の採用・差し込みのどれかが変わったリージョン。
    public var regions: Set<String> = []
    /// 微調整（`ed.override`）が変わった版。
    public var editions: Set<String> = []
    /// 書名などのシートの項目か、周回。
    public var sheet = false
    public init() {}

    public var isEmpty: Bool { strokes.isEmpty && objects.isEmpty && regions.isEmpty && editions.isEmpty && !sheet }
}

extension SheetState {
    /// そのグループが書いた項目を集める。無効にしたグループでもよい。
    ///
    /// 専用の索引は持たず、状態の中を 1 回なめる。値の比較はグループの番号だけなので、10 万 op でも速い。
    public func items(writtenBy group: String) -> TouchedItems {
        var out = TouchedItems()
        guard let g = groups.names.firstIndex(of: group).map(Int32.init) else { return out }
        func hit<V>(_ history: History<V>) -> Bool { history.entries.contains { $0.group == g } }
        func hit(_ fields: FieldSet) -> Bool { fields.tracks.contains { hit($0.history) } }
        func hit(_ anchors: [AnchorTrack]) -> Bool { anchors.contains { hit($0.history) } }

        for (sid, t) in strokeTracks
        where hit(t.adds) || hit(t.dels) || hit(t.anchors) || hit(t.transforms) || hit(t.colors) || hit(t.inkTypes)
            || t.tags.contains(where: { hit($0.history) }) || hit(t.shapes)
        {
            out.strokes.insert(sid)
        }
        for (oid, t) in objectTracks where hit(t.adds) || hit(t.dels) || hit(t.fields) || hit(t.anchors) { out.objects.insert(oid) }
        for (rid, t) in regionTracks where hit(t.adds) || hit(t.fields) { out.regions.insert(rid) }
        for (rid, history) in adoptions where hit(history) { out.regions.insert(rid) }
        for (rid, inserts) in insertTracks where inserts.values.contains(where: { hit($0.adds) || hit($0.dels) }) { out.regions.insert(rid) }
        for (eid, blocks) in overrideTracks where blocks.values.contains(where: hit) { out.editions.insert(eid) }
        out.sheet = hit(sheetFields) || lapStarts.values.contains(where: hit)
        return out
    }
}
