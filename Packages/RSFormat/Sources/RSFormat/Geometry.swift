import Foundation

public struct Point2D: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    public static let zero = Point2D(0, 0)
    public static func + (a: Point2D, b: Point2D) -> Point2D { Point2D(a.x + b.x, a.y + b.y) }
    public static func - (a: Point2D, b: Point2D) -> Point2D { Point2D(a.x - b.x, a.y - b.y) }
}

public struct Rect2D: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    public init(_ x: Double, _ y: Double, _ width: Double, _ height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }
    public var origin: Point2D { Point2D(x, y) }
    public var center: Point2D { Point2D(x + width / 2, y + height / 2) }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public func contains(_ p: Point2D) -> Bool { p.x >= x && p.x <= maxX && p.y >= y && p.y <= maxY }
}

/// 回転と拡縮だけの変形 `[a,b,c,d]`。並びは CGAffineTransform と同じで、
/// `x' = a·x + c·y`、`y' = b·x + d·y`。
public struct Linear2D: Hashable, Sendable {
    public var a: Double
    public var b: Double
    public var c: Double
    public var d: Double
    public init(_ a: Double, _ b: Double, _ c: Double, _ d: Double) { self.a = a; self.b = b; self.c = c; self.d = d }
    public static let identity = Linear2D(1, 0, 0, 1)

    public func apply(_ p: Point2D) -> Point2D { Point2D(a * p.x + c * p.y, b * p.x + d * p.y) }
    public func scaled(by s: Double) -> Linear2D { Linear2D(a * s, b * s, c * s, d * s) }

    /// 先に self、後で next を掛けた変形。
    public func then(_ next: Linear2D) -> Linear2D {
        Linear2D(
            next.a * a + next.c * b, next.b * a + next.d * b,
            next.a * c + next.c * d, next.b * c + next.d * d)
    }

    /// inkc には float32 で入る。書く前から同じ値にそろえておくと、書いた端末と読んだ端末で配置が一致する。
    public var float32: Linear2D { Linear2D(Double(Float(a)), Double(Float(b)), Double(Float(c)), Double(Float(d))) }

    var isFinite: Bool { a.isFinite && b.isFinite && c.isFinite && d.isFinite }
}

/// `[a,b,c,d,tx,ty]`。PKStroke の `transform` と同じ並び。
public struct Affine2D: Hashable, Sendable {
    public var linear: Linear2D
    public var translation: Point2D
    public init(linear: Linear2D, translation: Point2D) { self.linear = linear; self.translation = translation }
    public init(_ a: Double, _ b: Double, _ c: Double, _ d: Double, _ tx: Double, _ ty: Double) {
        self.init(linear: Linear2D(a, b, c, d), translation: Point2D(tx, ty))
    }
    public static let identity = Affine2D(linear: .identity, translation: .zero)
    public func apply(_ p: Point2D) -> Point2D { linear.apply(p) + translation }
}
