import Foundation
import RSFormat

// RSFormat の幾何の型に、キャンバスで要る計算を足す。

extension Point2D {
    public static func * (p: Point2D, s: Double) -> Point2D { Point2D(p.x * s, p.y * s) }
    public func distance(to o: Point2D) -> Double { (x - o.x).magnitude < 1e-12 ? (y - o.y).magnitude : ((x - o.x) * (x - o.x) + (y - o.y) * (y - o.y)).squareRoot() }

    /// 線分 ab までの距離。
    public func distance(toSegment a: Point2D, _ b: Point2D) -> Double {
        let ab = b - a, length2 = ab.x * ab.x + ab.y * ab.y
        guard length2 > 0 else { return distance(to: a) }
        let t = min(1, max(0, ((x - a.x) * ab.x + (y - a.y) * ab.y) / length2))
        return distance(to: a + ab * t)
    }
}

extension Rect2D {
    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) { self.init(minX, minY, maxX - minX, maxY - minY) }

    /// 点を全部含む最小の矩形。点が無ければ nil。
    public init?(enclosing points: some Sequence<Point2D>) {
        var box: (Double, Double, Double, Double)?
        for p in points {
            box = box.map { (min($0.0, p.x), min($0.1, p.y), max($0.2, p.x), max($0.3, p.y)) } ?? (p.x, p.y, p.x, p.y)
        }
        guard let b = box else { return nil }
        self.init(minX: b.0, minY: b.1, maxX: b.2, maxY: b.3)
    }

    /// 重なっている所。離れていれば nil。
    public func intersection(_ o: Rect2D) -> Rect2D? {
        let l = max(x, o.x), t = max(y, o.y), r = min(maxX, o.maxX), b = min(maxY, o.maxY)
        return r >= l && b >= t ? Rect2D(l, t, r - l, b - t) : nil
    }
    public func union(_ o: Rect2D) -> Rect2D {
        Rect2D(minX: min(x, o.x), minY: min(y, o.y), maxX: max(maxX, o.maxX), maxY: max(maxY, o.maxY))
    }
    public func intersects(_ o: Rect2D) -> Bool { x <= o.maxX && o.x <= maxX && y <= o.maxY && o.y <= maxY }
    public func insetBy(_ d: Double) -> Rect2D { Rect2D(x + d, y + d, width - 2 * d, height - 2 * d) }
    public func offsetBy(_ p: Point2D) -> Rect2D { Rect2D(x + p.x, y + p.y, width, height) }

    /// 2 つの矩形の間の距離。重なっていれば 0。
    public func distance(to o: Rect2D) -> Double {
        let dx = max(0, o.x - maxX, x - o.maxX), dy = max(0, o.y - maxY, y - o.maxY)
        return (dx * dx + dy * dy).squareRoot()
    }
    public var corners: [Point2D] { [Point2D(x, y), Point2D(maxX, y), Point2D(maxX, maxY), Point2D(x, maxY)] }
}

extension Linear2D {
    public static func scale(_ s: Double) -> Linear2D { Linear2D(s, 0, 0, s) }
    public static func rotation(_ radians: Double) -> Linear2D {
        Linear2D(cos(radians), sin(radians), -sin(radians), cos(radians))
    }
    public func isClose(to o: Linear2D, tolerance: Double = 1e-6) -> Bool {
        abs(a - o.a) < tolerance && abs(b - o.b) < tolerance && abs(c - o.c) < tolerance && abs(d - o.d) < tolerance
    }
    /// 面積の倍率の平方根。線の太さの目安に使う。
    public var meanScale: Double { abs(a * d - b * c).squareRoot() }
}

extension Affine2D {
    /// `center` を動かさずに `linear` を掛け、その後で `offset` だけ動かす。
    public static func about(_ center: Point2D, _ linear: Linear2D, offset: Point2D = .zero) -> Affine2D {
        Affine2D(linear: linear, translation: center - linear.apply(center) + offset)
    }
    public static func translation(_ p: Point2D) -> Affine2D { Affine2D(linear: .identity, translation: p) }

    /// 矩形を写した結果の外接矩形。
    public func bounds(of r: Rect2D) -> Rect2D { Rect2D(enclosing: r.corners.map(apply))! }
}
