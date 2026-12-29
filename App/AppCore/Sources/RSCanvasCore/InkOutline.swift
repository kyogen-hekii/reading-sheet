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

    /// 線の全体の形。破線・点線の区切りは見ない（見たままの形は `traces`）。
    /// - Parameter tolerance: 曲線を折れ線にするときの細かさ（pt）
    /// - Returns: ストロークのローカル座標での形。点が無ければ nil
    public static func trace(_ r: StrokeRecord, tolerance: Double = 0.06) -> Trace? {
        let n = r.x.count
        guard n > 0, r.y.count == n, r.width.count == n, r.height.count == n, r.opacity.count == n else { return nil }
        let opacity = r.opacity.reduce(0.0) { $0 + Double($1) } / Double(n)
        // 平たいペン先（マーカーなど）は、縦横の平均の太さの丸で近似する。
        let nodes = nodes(r)
        let extent = (nodes.map(\.p.x).max()! - nodes.map(\.p.x).min()!) + (nodes.map(\.p.y).max()! - nodes.map(\.p.y).min()!)
        guard n > 1, extent > 0.05 else { return Trace(shape: .dot(nodes[0].p, radius: max(0.1, nodes.map(\.half).max()!)), opacity: opacity) }

        return Trace(shape: shape(sample(nodes), tolerance), opacity: opacity)
    }

    /// 見たままの形。実線なら 1 つ、破線・点線（`ink.dash`）なら描く区間ごとに 1 つ。見える所が無ければ空。
    public static func traces(_ r: StrokeRecord, tolerance: Double = 0.06) -> [Trace] {
        guard let whole = trace(r, tolerance: tolerance) else { return [] }
        guard let dash = r.dash, let pieces = cut(sample(nodes(r)), dash) else { return [whole] }
        return pieces.map { Trace(shape: shape($0, tolerance), opacity: whole.opacity) }
    }

    private static func shape(_ s: [Node], _ tolerance: Double) -> Shape {
        guard s.count > 1, length(s) > 0.05 else { return .dot(s[0].p, radius: max(0.1, s.map(\.half).max()!)) }
        let spine = simplify(s, tolerance)
        let widths = spine.map(\.half), widest = widths.max()!, thinnest = widths.min()!
        if widest - thinnest <= max(0.04, widest * 0.05) { return .line(spine.map(\.p), width: max(0.1, widest + thinnest)) }
        return .area(outline(spine))
    }

    /// `at` は点列の番号を実数にしたもの（`PKStrokePath` の `parametricValue` と同じ数え方）。
    private struct Node { var p: Point2D; var half: Double; var at = 0.0 }

    private static func nodes(_ r: StrokeRecord) -> [Node] {
        r.x.indices.map { Node(p: Point2D(Double(r.x[$0]), Double(r.y[$0])), half: (Double(r.width[$0]) + Double(r.height[$0])) / 4) }
    }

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
                // 始めと終わりの区間は、端の点まで延ばした分なので、番号は進まない。
                let at = min(Double(nodes.count - 1), max(0, Double(i - 1) + t))
                out.append(Node(p: Point2D(mix(\.p.x), mix(\.p.y)), half: mix(\.half), at: at))
            }
        }
        out.append(Node(p: nodes[nodes.count - 1].p, half: nodes[nodes.count - 1].half, at: Double(nodes.count - 1)))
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

    // MARK: 破線・点線（U-28）

    /// 曲線に沿った長さ（始まりから、それぞれの点まで）。
    private static func lengths(_ s: [Node]) -> [Double] {
        var out = [0.0]
        out.reserveCapacity(s.count)
        for i in s.indices.dropFirst() { out.append(out[i - 1] + s[i].p.distance(to: s[i - 1].p)) }
        return out
    }
    private static func length(_ s: [Node]) -> Double { lengths(s).last ?? 0 }

    /// 描く区間だけを切り出す。
    /// - Returns: 区切らずに描くべきとき（触れただけの点、線に対して繰り返しが細かすぎるとき）は nil
    private static func cut(_ s: [Node], _ dash: InkDash) -> [[Node]]? {
        let marks = lengths(s), total = marks.last ?? 0, period = dash.period
        guard dash.isValid, total > 0.05, total / period < 5_000 else { return nil }
        /// 長さ `d` の所と、その直前の点の番号
        func at(_ d: Double) -> (Int, Node) {
            var lo = 0, hi = marks.count - 1
            while hi - lo > 1 { let mid = (lo + hi) / 2; if marks[mid] <= d { lo = mid } else { hi = mid } }
            let long = marks[hi] - marks[lo], t = long > 0 ? min(1, max(0, (d - marks[lo]) / long)) : 0, a = s[lo], b = s[hi]
            return (lo, Node(p: a.p + (b.p - a.p) * t, half: a.half + (b.half - a.half) * t, at: a.at + (b.at - a.at) * t))
        }
        var out: [[Node]] = [], n = 0
        // 今の区間の始まり。線の始まりより手前（負）から数え始める。
        var start = -Double(dash.phase).truncatingRemainder(dividingBy: period)
        while start <= total {
            let on = Double(dash.pattern[n]), from = max(0, start), to = min(total, start + on)
            if on == 0, start >= 0 {
                out.append([at(start).1])
            } else if to > from {
                let (i, a) = at(from), (j, b) = at(to)
                out.append([a] + (i < j ? s[(i + 1)...j].filter { $0.p != a.p && $0.p != b.p } : []) + [b])
            }
            start += on + Double(dash.pattern[n + 1])
            n = (n + 2) % dash.pattern.count
        }
        return out
    }

    /// `PKStroke.mask` に渡す、破線・点線の窓。
    ///
    /// 描く区間ごとの閉じた図形を並べたもので、塗りは非ゼロ規則。座標は点列と同じ（`transform` を掛ける前）。
    /// 横には線より少し広くし、線の縁とざらつきは PencilKit が描いたままにする。端だけを、線の太さの丸で切る。
    /// - Returns: 区切らずに描くべきときは nil。見える所が無ければ空
    public static func dashMask(_ points: [Point2D], widths: [Double], dash: InkDash) -> [SVGPath.Element]? {
        guard points.count > 1, widths.count == points.count,
              let pieces = cut(sample(zip(points, widths).map { Node(p: $0, half: $1 / 2) }), dash) else { return nil }
        return pieces.flatMap { piece -> [SVGPath.Element] in
            let half = max(0.1, piece.map(\.half).max()!)
            guard piece.count > 1, length(piece) > 0.05 else { return circle(piece[0].p, half) }
            let p = outline(simplify(piece, 0.06), margin: max(0.5, half * 0.3))
            return [.move(p[0])] + p.dropFirst().map { .line($0) } + [.close]
        }
    }

    /// 円。`outline` と同じ向きに回る（線が交わる所で、重なった窓が打ち消し合わないように）。
    private static func circle(_ c: Point2D, _ r: Double) -> [SVGPath.Element] {
        let k = r * 0.5522847498
        func p(_ x: Double, _ y: Double) -> Point2D { Point2D(c.x + x, c.y + y) }
        return [.move(p(r, 0)), .curve(p(r, -k), p(k, -r), p(0, -r)), .curve(p(-k, -r), p(-r, -k), p(-r, 0)), .curve(p(-r, k), p(-k, r), p(0, r)),
                .curve(p(k, r), p(r, k), p(r, 0)), .close]
    }

    /// 点列の番号 `parameter`（`PKStroke.substroke(range:)` に渡す実数）までの、曲線に沿った長さ。
    public static func length(of points: [Point2D], to parameter: Double) -> Double {
        measure(points) { s, marks in
            guard let i = s.firstIndex(where: { $0.at >= parameter }) else { return marks.last ?? 0 }
            guard i > 0, s[i].at > s[i - 1].at else { return marks[i] }
            return marks[i - 1] + (marks[i] - marks[i - 1]) * (parameter - s[i - 1].at) / (s[i].at - s[i - 1].at)
        }
    }
    /// 曲線の上で `p` にいちばん近い所までの長さ。
    public static func length(of points: [Point2D], near p: Point2D) -> Double {
        measure(points) { s, marks in
            var best = (away: Double.infinity, length: 0.0)
            for i in s.indices.dropFirst() {
                let a = s[i - 1].p, d = s[i].p - a, long = d.x * d.x + d.y * d.y
                let t = long > 0 ? min(1, max(0, ((p.x - a.x) * d.x + (p.y - a.y) * d.y) / long)) : 0, away = p.distance(to: a + d * t)
                if away < best.away { best = (away, marks[i - 1] + (marks[i] - marks[i - 1]) * t) }
            }
            return best.length
        }
    }
    private static func measure(_ points: [Point2D], _ body: ([Node], [Double]) -> Double) -> Double {
        guard points.count > 1 else { return 0 }
        let s = sample(points.map { Node(p: $0, half: 0) })
        return body(s, lengths(s))
    }

    /// - Parameter margin: 両脇を広げる幅。端の丸みは広げない
    private static func outline(_ spine: [Node], margin: Double = 0) -> [Point2D] {
        let last = spine.count - 1
        /// 前後の点から決めた向き（単位ベクトル）
        let ways = spine.indices.map { i -> Point2D in
            let a = spine[max(0, i - 1)].p, b = spine[min(last, i + 1)].p, d = hypot(b.x - a.x, b.y - a.y)
            return d > 1e-9 ? Point2D((b.x - a.x) / d, (b.y - a.y) / d) : Point2D(1, 0)
        }
        func side(_ i: Int, _ sign: Double) -> Point2D {
            let w = ways[i], h = (max(0.05, spine[i].half) + margin) * sign
            return Point2D(spine[i].p.x - w.y * h, spine[i].p.y + w.x * h)
        }
        /// 端の丸み。`from` 側の横から、反対の横まで
        func cap(_ i: Int, from sign: Double) -> [Point2D] {
            let w = ways[i], h = max(0.05, spine[i].half), start = atan2(w.x * sign, -w.y * sign)
            // 太い線でも角張って見えないように、弦と弧のずれが 0.05pt に収まるまで刻む。
            let count = max(6, Int((Double.pi / (2 * acos(max(0, 1 - 0.05 / h)))).rounded(.up)))
            // 両脇を広げたときは、線の縁まで戻ってから丸める。
            return (margin > 0 ? 0..<(count + 1) : 1..<count).map { k in
                let angle = start - Double.pi * Double(k) / Double(count)
                return Point2D(spine[i].p.x + cos(angle) * h, spine[i].p.y + sin(angle) * h)
            }
        }
        return spine.indices.map { side($0, 1) } + cap(last, from: 1) + spine.indices.reversed().map { side($0, -1) } + cap(0, from: -1)
    }
}
