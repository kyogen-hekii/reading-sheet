import Foundation
import RSFormat

/// PDF のページの座標（左下が原点で y が上向き、回転の前）と、画面のページの座標（左上が原点で y が下向き、回転の後）の行き来。
public struct PDFSpace: Equatable, Sendable {
    /// 切り抜きの枠（PDF の座標）
    public var crop: Rect2D
    /// 時計回りの度（0・90・180・270）
    public var rotation: Int

    public init(crop: Rect2D, rotation: Int) { self.crop = crop; self.rotation = ((rotation % 360) + 360) % 360 / 90 * 90 }

    public var width: Double { rotation % 180 == 0 ? crop.width : crop.height }
    public var height: Double { rotation % 180 == 0 ? crop.height : crop.width }

    public func toView(_ p: Point2D) -> Point2D {
        let x = p.x - crop.x, y = p.y - crop.y
        switch rotation {
        case 90: return Point2D(y, x)
        case 180: return Point2D(crop.width - x, y)
        case 270: return Point2D(crop.height - y, crop.width - x)
        default: return Point2D(x, crop.height - y)
        }
    }
    public func toPDF(_ p: Point2D) -> Point2D {
        let q = switch rotation {
        case 90: Point2D(p.y, p.x)
        case 180: Point2D(crop.width - p.x, p.y)
        case 270: Point2D(crop.width - p.y, crop.height - p.x)
        default: Point2D(p.x, crop.height - p.y)
        }
        return Point2D(q.x + crop.x, q.y + crop.y)
    }
    public func toView(_ r: Rect2D) -> Rect2D { box(toView(r.origin), toView(Point2D(r.maxX, r.maxY))) }
    public func toPDF(_ r: Rect2D) -> Rect2D { box(toPDF(r.origin), toPDF(Point2D(r.maxX, r.maxY))) }
    private func box(_ a: Point2D, _ b: Point2D) -> Rect2D { Rect2D(min(a.x, b.x), min(a.y, b.y), abs(a.x - b.x), abs(a.y - b.y)) }
}
