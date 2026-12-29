import Foundation

/// 座標はすべて 1/64pt の格子に載せる。
/// 格子の上の値は 2 進小数で正確に表せるので、足し算の順番や端末によって端数がずれない（決定論性の土台）。
/// 割り算・掛け算の結果は、使う前に必ずここを通す。
@inlinable public func snap(_ v: Double) -> Double { (v * 64).rounded() / 64 }

/// 幅を分けるとき用。切り上げると、合計が元の幅を超える。
func snapDown(_ v: Double) -> Double { (v * 64).rounded(.down) / 64 }

public struct Point: Equatable, Hashable, Sendable {
    public var x: Double, y: Double
    public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

public struct Size: Equatable, Hashable, Sendable {
    public var w: Double, h: Double
    public init(_ w: Double, _ h: Double) { self.w = w; self.h = h }
}

public struct Rect: Equatable, Hashable, Sendable {
    public var x: Double, y: Double, w: Double, h: Double
    public init(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    public var maxX: Double { x + w }
    public var maxY: Double { y + h }
    public var midX: Double { snap(x + w / 2) }
    public var midY: Double { snap(y + h / 2) }

    public func union(_ o: Rect) -> Rect {
        let l = min(x, o.x), t = min(y, o.y)
        return Rect(l, t, max(maxX, o.maxX) - l, max(maxY, o.maxY) - t)
    }
    public func contains(_ p: Point) -> Bool { p.x >= x && p.x < maxX && p.y >= y && p.y < maxY }
    public func offset(_ dx: Double, _ dy: Double) -> Rect { Rect(x + dx, y + dy, w, h) }
    public func inset(_ dx: Double, _ dy: Double) -> Rect { Rect(x + dx, y + dy, w - 2 * dx, h - 2 * dy) }
    /// 2 つの矩形のあいだの最短距離。重なっていれば 0。
    public func distance(to o: Rect) -> Double {
        let dx = max(0, max(o.x - maxX, x - o.maxX)), dy = max(0, max(o.y - maxY, y - o.maxY))
        return (dx * dx + dy * dy).squareRoot()
    }
}

// JSON では `[x,y]`・`[w,h]`・`[x,y,w,h]`（DESIGN.md の bbox・size と同じ並び）。
extension Point: Codable {
    public init(from d: Decoder) throws {
        var c = try d.unkeyedContainer(); x = try c.decode(Double.self); y = try c.decode(Double.self)
    }
    public func encode(to e: Encoder) throws { var c = e.unkeyedContainer(); try c.encode(x); try c.encode(y) }
}
extension Size: Codable {
    public init(from d: Decoder) throws {
        var c = try d.unkeyedContainer(); w = try c.decode(Double.self); h = try c.decode(Double.self)
    }
    public func encode(to e: Encoder) throws { var c = e.unkeyedContainer(); try c.encode(w); try c.encode(h) }
}
extension Rect: Codable {
    public init(from d: Decoder) throws {
        var c = try d.unkeyedContainer()
        x = try c.decode(Double.self); y = try c.decode(Double.self)
        w = try c.decode(Double.self); h = try c.decode(Double.self)
    }
    public func encode(to e: Encoder) throws {
        var c = e.unkeyedContainer(); try c.encode(x); try c.encode(y); try c.encode(w); try c.encode(h)
    }
}
