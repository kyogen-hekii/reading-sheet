import Foundation
import RSFormat

/// 同じ行で続けて引いたマーカーに、同じ描画グループを割り当てる（§3.6「マーカーの重なり」。S12 で確かめる）。
public struct MarkerGroups: Sendable {
    private struct Last: Sendable {
        var group: UUID
        var bounds: Rect2D
        var color: [Float]
        var time: Double
    }
    private var last: Last?
    /// 続けて引いたとみなす間（秒）
    public var seconds = 4.0

    public init() {}

    /// - Returns: このストロークの `renderGroupID`
    public mutating func assign(bounds: Rect2D, color: [Float], time: Double, make: () -> UUID = UUID.init) -> UUID {
        let same = last.map { l in
            // 同じ行: 縦に半分以上重なる。
            let overlap = min(l.bounds.maxY, bounds.maxY) - max(l.bounds.y, bounds.y)
            return l.color == color && time - l.time <= seconds && overlap >= 0.5 * min(l.bounds.height, bounds.height)
        } ?? false
        let group = same ? last!.group : make()
        last = Last(group: group, bounds: same ? last!.bounds.union(bounds) : bounds, color: color, time: time)
        return group
    }
    public mutating func reset() { last = nil }
}
