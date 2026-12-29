import Foundation
import RSCanvasCore
import RSFormat

/// 起動したときに、どこを開くか（§5.4 A・B、§3.4 の `RKSheet.launchTarget`）。
public struct LaunchTarget: Equatable, Sendable {
    public var rid: String?
    /// シートの座標での、画面の左上
    public var offset: Point2D
    public var scale: Double

    /// 前に見ていた所。リージョンの高さが変わっていても、同じリージョンの同じ所を出す。
    public static func restore(_ launch: LaunchState, scene: SheetScene, zoom: ZoomModel) -> LaunchTarget {
        let scale = min(zoom.maximum, max(zoom.minimum, launch.scale))
        let top = launch.rid.flatMap(scene.top)
        let p = clamped(Point2D(launch.offsetX, top.map { $0 + launch.offsetInRegion } ?? 0), scene, zoom, scale)
        return LaunchTarget(rid: launch.rid.flatMap { scene.region($0) == nil ? nil : $0 } ?? scene.regions.first?.rid, offset: p, scale: scale)
    }

    /// アプリの外で聞いたとき: 最後に触ったリージョンの、次の章。
    public static func nextChapter(after rid: String?, state: SheetState) -> String? {
        let chapters = state.regions.filter { $0.kind == "chapter" && !$0.isHidden }.map(\.rid)
        guard let rid, let i = chapters.firstIndex(of: rid) else { return chapters.first }
        return chapters.indices.contains(i + 1) ? chapters[i + 1] : chapters[i]
    }

    /// `sheet.focus` と目次からの移動。拾い帯の先頭・見出し・終わり。
    public static func offset(rid: String, at point: AppCommand.FocusPoint, scene: SheetScene, zoom: ZoomModel, scale: Double, visibleHeight: Double) -> Point2D? {
        guard let top = scene.top(of: rid), let region = scene.region(rid) else { return nil }
        let y = switch point {
        case .header: top - 8
        case .pickStrip: top + (region.bands[.picks]?.y ?? 0) - 16
        case .end: top + region.height - visibleHeight / scale
        }
        return clamped(Point2D(0, y), scene, zoom, scale)
    }

    /// 端からはみ出さない位置（シートの座標のまま）。
    private static func clamped(_ p: Point2D, _ scene: SheetScene, _ zoom: ZoomModel, _ scale: Double) -> Point2D {
        zoom.clamped(p * scale, scale: scale, contentHeight: scene.height) * (1 / scale)
    }

    /// 動くものを画面に入れるのに要る、最小の移動（答えに追従する。§5.1.3）。`target` と `answer` の両方が入らなければ、答えの下の端を優先する。
    public static func follow(answer: Rect2D, target: Rect2D?, viewport: Rect2D, margin: Double = 24) -> Double {
        let bottom = answer.maxY + margin, top = min(target?.y ?? answer.y, answer.y) - margin
        var y = viewport.y
        if bottom > y + viewport.height { y = bottom - viewport.height }
        if top < y, bottom - top <= viewport.height { y = top }
        return y - viewport.y
    }
}
