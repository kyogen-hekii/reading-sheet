import CoreGraphics
import RSCanvasCore
import RSFormat
import UIKit

extension CGPoint {
    public init(_ p: Point2D) { self.init(x: p.x, y: p.y) }
    public var core: Point2D { Point2D(Double(x), Double(y)) }
}
extension CGRect {
    public init(_ r: Rect2D) { self.init(x: r.x, y: r.y, width: r.width, height: r.height) }
    public var core: Rect2D { Rect2D(Double(origin.x), Double(origin.y), Double(width), Double(height)) }
}
extension CGAffineTransform {
    public init(_ t: Affine2D) { self.init(a: t.linear.a, b: t.linear.b, c: t.linear.c, d: t.linear.d, tx: t.translation.x, ty: t.translation.y) }
    public var core: Affine2D { Affine2D(Double(a), Double(b), Double(c), Double(d), Double(tx), Double(ty)) }
}
extension Paint.RGBA {
    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
    public var uiColor: UIColor { UIColor(red: r, green: g, blue: b, alpha: a) }
}
extension UIColor {
    /// sRGB の RGBA（0〜1）
    var rgba: [Float] {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        _ = getRed(&r, green: &g, blue: &b, alpha: &a)
        return [Float(r), Float(g), Float(b), Float(a)]
    }
    convenience init(rgba c: [Double]) { self.init(red: c.first ?? 0, green: c.count > 1 ? c[1] : 0, blue: c.count > 2 ? c[2] : 0, alpha: c.count > 3 ? c[3] : 1) }
}

extension SVGPath {
    public static func path(_ elements: [Element]) -> CGPath {
        let path = CGMutablePath()
        for e in elements {
            switch e {
            case .move(let a): path.move(to: CGPoint(a))
            case .line(let a): path.addLine(to: CGPoint(a))
            case .quad(let c, let a): path.addQuadCurve(to: CGPoint(a), control: CGPoint(c))
            case .curve(let c, let d, let a): path.addCurve(to: CGPoint(a), control1: CGPoint(c), control2: CGPoint(d))
            case .close: path.closeSubpath()
            }
        }
        return path
    }

    static func elements(_ path: CGPath) -> [Element] {
        var out: [Element] = []
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: out.append(.move(p[0].core))
            case .addLineToPoint: out.append(.line(p[0].core))
            case .addQuadCurveToPoint: out.append(.quad(p[0].core, p[1].core))
            case .addCurveToPoint: out.append(.curve(p[0].core, p[1].core, p[2].core))
            case .closeSubpath: out.append(.close)
            @unknown default: break
            }
        }
        return out
    }
}
