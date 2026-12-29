import Foundation
import RSFormat

/// 手書きの線を、ベクタの図形にする（PDF の書き出し。§5.9）。
///
/// PencilKit の描画が PDF の中でベクタになるかは公開されていないので、点列から自分で輪郭を作る道を持つ。
/// 点列は一様 3 次 B スプラインの制御点として扱う（`PKStrokePath` の定義と同じ）。
public enum InkOutline {
    public enum Shape: Equatable, Sendable {
        /// 太さの変わらない線（端は丸）
        case line([Point2D], width: Double)
        /// 太さの変わる線の輪郭。閉じた多角形で、塗りは非ゼロ規則
        case area([Point2D])
        case dot(Point2D, radius: Double)
    }
    public struct Trace: Equatable, Sendable {
        public var shape: Shape
        /// 点ごとの濃さの平均
        public var opacity: Double
    }

    /// ざらつきのある見た目が本体の一部なので、輪郭だけでは表せない種類。
    public static func needsTexture(_ inkType: String) -> Bool { ["pencil", "crayon", "watercolor"].contains(inkType) }

    /// - Parameter tolerance: 曲線を折れ線にするときの細かさ（pt）
    /// - Returns: ストロークのローカル座標での形。点が無ければ nil
    public static func trace(_ r: StrokeRecord, tolerance: Double = 0.06) -> Trace? {
        let n = r.x.count
        guard n > 0, r.y.count == n, r.width.count == n, r.height.count == n, r.opacity.count == n else { return nil }
        let opacity = r.opacity.reduce(0.0) { $0 + Double($1) } / Double(n)
        // 平たいペン先（マーカーなど）は、縦横の平均の太さの丸で近似する。
        let nodes = (0..<n).map { Node(p: Point2D(Double(r.x[$0]), Double(r.y[$0])), half: (Double(r.width[$0]) + Double(r.height[$0])) / 4) }
        let extent = (nodes.map(\.p.x).max()! - nodes.map(\.p.x).min()!) + (nodes.map(\.p.y).max()! - nodes.map(\.p.y).min()!)
        guard n > 1, extent > 0.05 else { return Trace(shape: .dot(nodes[0].p, radius: max(0.1, nodes.map(\.half).max()!)), opacity: opacity) }

        let spine = simplify(sample(nodes), tolerance)
        let widths = spine.map(\.half), widest = widths.max()!, thinnest = widths.min()!
        if widest - thinnest <= max(0.04, widest * 0.05) {
            return Trace(shape: .line(spine.map(\.p), width: max(0.1, widest + thinnest)), opacity: opacity)
        }
        return Trace(shape: .area(outline(spine)), opacity: opacity)
    }

    private struct Node { var p: Point2D; var half: Double }

    /// 端の点を重ねて、曲線が両端の点から始まり両端の点で終わるようにする。
    private static func sample(_ nodes: [Node]) -> [Node] {
        let c = [nodes[0], nodes[0]] + nodes + [nodes[nodes.count - 1], nodes[nodes.count - 1]]
        var out: [Node] = []
        for i in 0..<(c.count - 3) {
            let (a, b, d, e) = (c[i], c[i + 1], c[i + 2], c[i + 3])
            let length = hypot(d.p.x - b.p.x, d.p.y - b.p.y), steps = min(12, max(1, Int((length / 1.0).rounded(.up))))
            for k in 0..<steps {
                let t = Double(k) / Double(steps), u = 1 - t
                let w = (u * u * u / 6, (3 * t * t * t - 6 * t * t + 4) / 6, (-3 * t * t * t + 3 * t * t + 3 * t + 1) / 6, t * t * t / 6)
                func mix(_ v: (Node) -> Double) -> Double { w.0 * v(a) + w.1 * v(b) + w.2 * v(d) + w.3 * v(e) }
                out.append(Node(p: Point2D(mix(\.p.x), mix(\.p.y)), half: mix(\.half)))
            }
        }
        out.append(nodes[nodes.count - 1])
        return out
    }

    /// 位置と太さの両方で見て、無くても変わらない点を間引く（Ramer–Douglas–Peucker）。
    private static func simplify(_ s: [Node], _ tolerance: Double) -> [Node] {
        guard s.count > 2 else { return s }
        var keep = [Bool](repeating: false, count: s.count)
        keep[0] = true; keep[s.count - 1] = true
        var stack = [(0, s.count - 1)]
        while let (lo, hi) = stack.popLast() {
            guard hi - lo > 1 else { continue }
            let a = s[lo], b = s[hi], dx = b.p.x - a.p.x, dy = b.p.y - a.p.y, long = dx * dx + dy * dy
            var worst = (0, 0.0)
            for i in (lo + 1)..<hi {
                let t = long > 0 ? min(1, max(0, ((s[i].p.x - a.p.x) * dx + (s[i].p.y - a.p.y) * dy) / long)) : 0
                let away = hypot(s[i].p.x - a.p.x - t * dx, s[i].p.y - a.p.y - t * dy), swell = abs(s[i].half - a.half - t * (b.half - a.half))
                if max(away, swell) > worst.1 { worst = (i, max(away, swell)) }
            }
            if worst.1 > tolerance { keep[worst.0] = true; stack.append((lo, worst.0)); stack.append((worst.0, hi)) }
        }
        return s.indices.filter { keep[$0] }.map { s[$0] }
    }

    private static func outline(_ spine: [Node]) -> [Point2D] {
        let last = spine.count - 1
        /// 前後の点から決めた向き（単位ベクトル）
        let ways = spine.indices.map { i -> Point2D in
            let a = spine[max(0, i - 1)].p, b = spine[min(last, i + 1)].p, d = hypot(b.x - a.x, b.y - a.y)
            return d > 1e-9 ? Point2D((b.x - a.x) / d, (b.y - a.y) / d) : Point2D(1, 0)
        }
        func side(_ i: Int, _ sign: Double) -> Point2D {
            let w = ways[i], h = max(0.05, spine[i].half) * sign
            return Point2D(spine[i].p.x - w.y * h, spine[i].p.y + w.x * h)
        }
        /// 端の丸み。`from` 側の横から、反対の横まで
        func cap(_ i: Int, from sign: Double) -> [Point2D] {
            let w = ways[i], h = max(0.05, spine[i].half), start = atan2(w.x * sign, -w.y * sign), count = 6
            return (1..<count).map { k in
                let angle = start - Double.pi * Double(k) / Double(count)
                return Point2D(spine[i].p.x + cos(angle) * h, spine[i].p.y + sin(angle) * h)
            }
        }
        return spine.indices.map { side($0, 1) } + cap(last, from: 1) + spine.indices.reversed().map { side($0, -1) } + cap(0, from: -1)
    }
}
