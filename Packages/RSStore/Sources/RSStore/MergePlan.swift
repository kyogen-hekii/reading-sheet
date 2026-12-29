import Foundation
import RSFormat

/// 裏の再生で分かった変更（§4.16「起動直後の合流」の 3）。
///
/// 見えていないリージョンの分はすぐ、見えている分は Pencil が離れて 1.0 秒たってから、`SheetSession.applyMerge` で反映する。
public struct MergePlan: Equatable, Sendable, Identifiable {
    public struct EditionChange: Equatable, Sendable {
        public var from: String?
        public var to: String?
    }
    public internal(set) var id = 0
    /// 中身か位置が変わるリージョン（描き直す範囲）。
    public var changedRegions: Set<String> = []
    public var addedStrokes: Set<UUID> = []
    public var removedStrokes: Set<UUID> = []
    /// アンカーか変形か見た目が変わるストローク。
    public var changedStrokes: Set<UUID> = []
    /// 増えた・消えた・変わったオブジェクト。
    public var changedObjects: Set<UUID> = []
    public var editionChanges: [String: EditionChange] = [:]
    /// 現在の版に付いたアンカーが無いもの。`RKTypeset.reanchor` で移し、`SheetSession` の自動のグループに書き足す（同 5）。
    public var strokesToReanchor: Set<UUID> = []
    public var objectsToReanchor: Set<UUID> = []
    /// 書名・周回など、リージョンの外の変更。
    public var sheetChanged = false

    public var isEmpty: Bool {
        changedRegions.isEmpty && addedStrokes.isEmpty && removedStrokes.isEmpty && changedStrokes.isEmpty && changedObjects.isEmpty
            && editionChanges.isEmpty && !sheetChanged
    }

    /// 2 つの状態の違い。画面の外で計算する。
    public init(from old: SheetState, to new: SheetState) {
        func index<T>(_ items: [T], _ id: (T) -> UUID) -> [UUID: T] { Dictionary(items.map { (id($0), $0) }, uniquingKeysWith: { a, _ in a }) }

        let (oldRegions, newRegions) = (old.regions, new.regions)
        let before = Dictionary(oldRegions.map { ($0.rid, $0) }, uniquingKeysWith: { a, _ in a })
        let after = Dictionary(newRegions.map { ($0.rid, $0) }, uniquingKeysWith: { a, _ in a })
        for rid in Set(before.keys).union(after.keys) {
            let (a, b) = (before[rid], after[rid])
            if a?.currentEdition != b?.currentEdition { editionChanges[rid] = .init(from: a?.currentEdition, to: b?.currentEdition) }
            let overridesChanged = (b?.currentEdition).map { old.overrides(of: $0) != new.overrides(of: $0) } ?? false
            if a != b || overridesChanged || old.inserts(in: rid) != new.inserts(in: rid) { changedRegions.insert(rid) }
        }

        let oldStrokes = index(old.strokes, \.sid), newStrokes = index(new.strokes, \.sid)
        for (sid, stroke) in newStrokes {
            let now = new.effectiveAnchor(ofStroke: sid)
            if case .reanchor = now { strokesToReanchor.insert(sid) }
            guard let previous = oldStrokes[sid] else {
                addedStrokes.insert(sid)
                if let now { changedRegions.insert(now.rid) }
                continue
            }
            let was = old.effectiveAnchor(ofStroke: sid)
            if was != now || previous != stroke {
                changedStrokes.insert(sid)
                for place in [was, now].compactMap({ $0 }) { changedRegions.insert(place.rid) }
            }
        }
        for sid in oldStrokes.keys where newStrokes[sid] == nil {
            removedStrokes.insert(sid)
            if let was = old.effectiveAnchor(ofStroke: sid) { changedRegions.insert(was.rid) }
        }

        let oldObjects = index(old.objects, \.oid), newObjects = index(new.objects, \.oid)
        for oid in Set(oldObjects.keys).union(newObjects.keys) {
            let (was, now) = (old.effectiveAnchor(ofObject: oid), new.effectiveAnchor(ofObject: oid))
            if case .reanchor? = now { objectsToReanchor.insert(oid) }
            if oldObjects[oid] != newObjects[oid] || was != now {
                changedObjects.insert(oid)
                for place in [was, now].compactMap({ $0 }) { changedRegions.insert(place.rid) }
            }
        }
        sheetChanged = old.fields != new.fields || old.laps != new.laps
    }
}
