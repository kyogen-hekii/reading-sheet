import Foundation
import RSFormat

/// 図形補正の結果（§3.4 の `ShapeFit`）。座標は入力と同じ系。
public struct ShapeFit: Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable { case line, arrow, rectangle, ellipse, triangle, polygon, star }
    public var kind: Kind
    /// 角の点（線と矢印は 2 点、楕円は外接矩形〔回転前〕の 4 隅）
    public var vertices: [Point2D]
    /// 楕円の回転（ラジアン）
    public var rotation: Double
    /// 元の線との平均のずれ ÷ 図形の大きさ。小さいほど良い
    public var error: Double

    public init(kind: Kind, vertices: [Point2D], rotation: Double = 0, error: Double = 0) {
        self.kind = kind; self.vertices = vertices; self.rotation = rotation; self.error = error
    }

    /// 描くための点列。矢印は軸と矢じりを 1 本の線でつなぐ。
    public func path(spacing: Double = 3) -> [Point2D] {
        switch kind {
        case .line: return Self.sample(vertices, spacing)
        case .arrow:
            let a = vertices[0], b = vertices[1], length = a.distance(to: b), head = min(max(8, length * 0.2), 24)
            let back = (a - b) * (head / max(length, 0.001))
            let left = b + Linear2D.rotation(.pi / 7).apply(back), right = b + Linear2D.rotation(-.pi / 7).apply(back)
            return Self.sample([a, b, left, b, right], spacing)
        case .ellipse:
            let box = Rect2D(enclosing: vertices)!, center = box.center, turn = Linear2D.rotation(rotation)
            let steps = max(24, Int(Double.pi * (box.width + box.height) / 2 / spacing))
            return (0...steps).map { n in
                let t = Double(n) / Double(steps) * 2 * .pi
                return center + turn.apply(Point2D(cos(t) * box.width / 2, sin(t) * box.height / 2))
            }
        case .rectangle, .triangle, .polygon, .star: return Self.sample(vertices + [vertices[0]], spacing)
        }
    }

    private static func sample(_ p: [Point2D], _ spacing: Double) -> [Point2D] {
        var out = [p[0]]
        for i in 1..<p.count {
            let steps = max(1, Int(p[i - 1].distance(to: p[i]) / spacing))
            for k in 1...steps { out.append(p[i - 1] + (p[i] - p[i - 1]) * (Double(k) / Double(steps))) }
            // 角が丸まらないように、同じ点を重ねる（PKStrokePath は B スプラインで結ぶ）。
            if i < p.count - 1 { out.append(p[i]); out.append(p[i]) }
        }
        return out
    }
}

/// 手で描いた線から図形を見分ける（§3.4・§5.9）。乱数も学習もない、角と当てはめだけの判定。
public enum ShapeRecognizer {
    public static func recognize(_ input: [Point2D]) -> ShapeFit? {
        let raw = resample(input, count: 96)
        guard raw.count > 8, let box = Rect2D(enclosing: raw) else { return nil }
        let size = (box.width * box.width + box.height * box.height).squareRoot()
        guard size > 12 else { return nil }
        let length = pathLength(raw), gap = raw[0].distance(to: raw[raw.count - 1])

        if let line = line(raw, length: length, gap: gap) { return line }
        if let arrow = arrow(raw, size: size) { return arrow }
        // 閉じているか: 始点と終点のすき間が、長さの 1/6 以内。
        guard gap < length / 6 else { return nil }

        let bends = corners(raw, tolerance: size * 0.045)
        // 五芒星は角が 5 つなので、多角形より先に見る。
        if let star = star(raw, bends, box: box, size: size) { return star }
        let corners = sharpened(bends, size: size)
        let ellipse = ellipse(raw, size: size)
        if corners.count != 3, let box = boxed(raw, bends, size: size), box.error < (ellipse?.error ?? 1) { return box }
        if (3...8).contains(corners.count) {
            let error = meanDistance(raw, polygon: corners) / size
            if error < 0.035, error < (ellipse?.error ?? 1) {
                switch corners.count {
                case 3: return ShapeFit(kind: .triangle, vertices: corners, error: error)
                case 4: return ShapeFit(kind: .rectangle, vertices: rectangle(corners, box) ?? corners, error: error).asQuadrilateral(corners)
                default: return ShapeFit(kind: .polygon, vertices: corners, error: error)
                }
            }
        }
        if let ellipse, ellipse.error < 0.04 { return ellipse }
        return nil
    }

    // MARK: 線と矢印

    private static func line(_ p: [Point2D], length: Double, gap: Double) -> ShapeFit? {
        let a = p[0], b = p[p.count - 1]
        guard gap > length * 0.93 else { return nil }
        let error = p.reduce(0) { $0 + $1.distance(toSegment: a, b) } / Double(p.count) / gap
        return error < 0.03 ? ShapeFit(kind: .line, vertices: aligned(a, b), error: error) : nil
    }

    /// ほぼ水平・垂直なら、そろえる（3 度以内）。
    private static func aligned(_ a: Point2D, _ b: Point2D) -> [Point2D] {
        let angle = atan2(b.y - a.y, b.x - a.x), quarter = (angle / (.pi / 2)).rounded() * (.pi / 2)
        guard abs(angle - quarter) < 3 * .pi / 180 else { return [a, b] }
        let mid = (a + b) * 0.5, half = Linear2D.rotation(quarter).apply(Point2D(a.distance(to: b) / 2, 0))
        return [mid - half, mid + half]
    }

    /// 軸を引いてから、先で折り返して矢じりを描いた 1 本の線。
    private static func arrow(_ p: [Point2D], size: Double) -> ShapeFit? {
        let c = simplify(p, tolerance: size * 0.04)
        guard (3...6).contains(c.count) else { return nil }
        let tail = c[0], tip = c[1], shaft = tail.distance(to: tip)
        guard shaft > size * 0.6 else { return nil }
        let rest = Array(c.dropFirst(2))
        // 矢じりの点は、どれも先の近くで、軸の側に戻っている。
        guard rest.allSatisfy({ q in
            let d = q.distance(to: tip)
            guard d > size * 0.03 else { return true }
            let along = ((q.x - tip.x) * (tail.x - tip.x) + (q.y - tip.y) * (tail.y - tip.y)) / (d * shaft)
            return d < shaft * 0.45 && along > 0.3
        }) else { return nil }
        let sides = rest.map { q in (tip.x - tail.x) * (q.y - tail.y) - (tip.y - tail.y) * (q.x - tail.x) }
        // 片側だけなら「✓」や「レ」かもしれない。両側に出ているものだけを矢印とみなす。
        guard (sides.max() ?? 0) > 0, (sides.min() ?? 0) < 0 else { return nil }
        let shaftPoints = p.prefix { $0.distance(to: tip) > size * 0.03 }
        let error = shaftPoints.reduce(0) { $0 + $1.distance(toSegment: tail, tip) } / Double(max(1, shaftPoints.count)) / shaft
        return error < 0.04 ? ShapeFit(kind: .arrow, vertices: aligned(tail, tip), error: error) : nil
    }

    // MARK: 閉じた図形

    /// 閉じた線の角。始点が辺の途中にあっても、余計な角にならない。
    private static func corners(_ p: [Point2D], tolerance: Double) -> [Point2D] {
        // いちばん離れた点（必ず角か、曲線の端）から始める。
        let center = p.reduce(Point2D.zero, +) * (1 / Double(p.count))
        let far = p.indices.max { p[$0].distance(to: center) < p[$1].distance(to: center) }!
        let turned = Array(p[far...]) + Array(p[..<far]) + [p[far]]
        var c = simplify(turned, tolerance: tolerance)
        c.removeLast()
        // ほとんど曲がっていない角と、近すぎる角を除く。
        var i = 0
        while c.count > 3, i < c.count {
            let a = c[(i + c.count - 1) % c.count], b = c[i], d = c[(i + 1) % c.count]
            let u = atan2(b.y - a.y, b.x - a.x), v = atan2(d.y - b.y, d.x - b.x)
            let bend = abs(atan2(sin(v - u), cos(v - u)))
            if bend < 20 * .pi / 180 || b.distance(to: d) < tolerance * 1.6 { c.remove(at: i); i = max(0, i - 1) } else { i += 1 }
        }
        return c
    }

    /// 丸く描かれた角は、短い辺をはさんだ 2 つの角に見える。両どなりの辺を延ばして、1 つの角に戻す。
    private static func sharpened(_ corners: [Point2D], size: Double) -> [Point2D] {
        var c = corners
        let short = size * 0.2
        while c.count > 3 {
            let n = c.count
            var best: (i: Int, tip: Point2D, length: Double)?
            for i in 0..<n {
                let b = c[i], d = c[(i + 1) % n], u = b - c[(i + n - 1) % n], v = d - c[(i + 2) % n], w = d - b
                let length = b.distance(to: d), cross = u.x * v.y - u.y * v.x
                // 両どなりより、はっきり短い辺だけ。もともと短い辺は角の丸みではない。
                guard length < min(short, best?.length ?? .infinity), abs(cross) > 1e-9,
                      min(Point2D.zero.distance(to: u), Point2D.zero.distance(to: v)) > length * 1.5 else { continue }
                // b + u·s ＝ d + v·t。どちらも延ばした先（正）で交わるときだけ。
                let s = (w.x * v.y - w.y * v.x) / cross, t = (w.x * u.y - w.y * u.x) / cross, tip = b + u * s
                if s > 0, t > 0, tip.distance(to: b) < short, tip.distance(to: d) < short { best = (i, tip, length) }
            }
            guard let best else { break }
            c[best.i] = best.tip
            c.remove(at: (best.i + 1) % n)
        }
        return c
    }

    /// 角が丸くても、線が外接する長方形の辺にほぼ沿っていれば、長方形とみなす。向きはいちばん長い辺に合わせる。
    private static func boxed(_ p: [Point2D], _ corners: [Point2D], size: Double) -> ShapeFit? {
        guard corners.count >= 4 else { return nil }
        let edges = corners.indices.map { (corners[$0], corners[($0 + 1) % corners.count]) }
        guard let (a, b) = edges.max(by: { $0.0.distance(to: $0.1) < $1.0.distance(to: $1.1) }) else { return nil }
        let angle = atan2(b.y - a.y, b.x - a.x), quarter = (angle / (.pi / 2)).rounded() * (.pi / 2), tilt = angle - quarter
        // 傾きが小さければ水平に、大きければその傾きのまま（`rectangle` と同じ）。
        let turn = abs(tilt) < 8 * .pi / 180 ? 0 : tilt
        let back = Linear2D.rotation(-tilt), local = p.map { back.apply($0) }
        guard let box = Rect2D(enclosing: local) else { return nil }
        let error = meanDistance(local, polygon: box.corners) / size
        guard error < 0.025, box.corners.allSatisfy({ c in local.contains { $0.distance(to: c) < size * 0.12 } }) else { return nil }
        let center = Linear2D.rotation(tilt).apply(box.center), forth = Linear2D.rotation(turn)
        return ShapeFit(kind: .rectangle, vertices: box.corners.map { center + forth.apply($0 - box.center) }, error: error)
    }

    /// 4 つの角がどれもほぼ直角なら、長方形に直す。
    private static func rectangle(_ c: [Point2D], _ box: Rect2D) -> [Point2D]? {
        for i in 0..<4 {
            let a = c[(i + 3) % 4] - c[i], b = c[(i + 1) % 4] - c[i]
            let cosine = (a.x * b.x + a.y * b.y) / max(0.001, Point2D.zero.distance(to: a) * Point2D.zero.distance(to: b))
            guard abs(cosine) < 0.26 else { return nil }  // 90 ± 15 度
        }
        let angle = atan2(c[1].y - c[0].y, c[1].x - c[0].x)
        let quarter = (angle / (.pi / 2)).rounded() * (.pi / 2), tilt = angle - quarter
        // 傾きが小さければ水平に、大きければその傾きのまま。
        let turn = abs(tilt) < 8 * .pi / 180 ? 0 : tilt
        let center = c.reduce(Point2D.zero, +) * 0.25, back = Linear2D.rotation(-turn), forth = Linear2D.rotation(turn)
        let local = c.map { back.apply($0 - center) }
        let w = local.reduce(0) { $0 + abs($1.x) } / 4, h = local.reduce(0) { $0 + abs($1.y) } / 4
        return [Point2D(-w, -h), Point2D(w, -h), Point2D(w, h), Point2D(-w, h)].map { center + forth.apply($0) }
    }

    private static func ellipse(_ p: [Point2D], size: Double) -> ShapeFit? {
        // 主軸は点の広がり（共分散）から求める。
        let c = p.reduce(Point2D.zero, +) * (1 / Double(p.count))
        var xx = 0.0, xy = 0.0, yy = 0.0
        for q in p { let d = q - c; xx += d.x * d.x; xy += d.x * d.y; yy += d.y * d.y }
        var angle = 0.5 * atan2(2 * xy, xx - yy)
        // 円に近いか、傾きが小さければ、軸を紙にそろえる。
        let spread = ((xx - yy) * (xx - yy) + 4 * xy * xy).squareRoot() / max(xx + yy, 0.001)
        let quarter = (angle / (.pi / 2)).rounded() * (.pi / 2)
        if spread < 0.12 || abs(angle - quarter) < 8 * .pi / 180 { angle = 0 }
        let back = Linear2D.rotation(-angle)
        guard let box = Rect2D(enclosing: p.map { back.apply($0 - c) }), box.width > 2, box.height > 2 else { return nil }
        let a = box.width / 2, b = box.height / 2, mid = box.center
        let error = p.reduce(0.0) { sum, q in
            let d = back.apply(q - c) - mid
            let r = ((d.x / a) * (d.x / a) + (d.y / b) * (d.y / b)).squareRoot()
            return sum + abs(r - 1) * min(a, b)
        } / Double(p.count) / size
        let center = c + Linear2D.rotation(angle).apply(mid)
        return ShapeFit(kind: .ellipse, vertices: Rect2D(center.x - a, center.y - b, 2 * a, 2 * b).corners, rotation: angle, error: error)
    }

    /// 一筆書きの五芒星（辺が交わる）か、10 個の角を持つ星形。
    private static func star(_ p: [Point2D], _ corners: [Point2D], box: Rect2D, size: Double) -> ShapeFit? {
        let isOutline = corners.count == 10, isPentagram = corners.count == 5
        guard isOutline || isPentagram else { return nil }
        let center = corners.reduce(Point2D.zero, +) * (1 / Double(corners.count))
        // 五芒星は中心のまわりを 2 周、星形の輪郭は 1 周する。
        var turned = 0.0
        for i in corners.indices {
            let a = corners[i] - center, b = corners[(i + 1) % corners.count] - center
            turned += atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)
        }
        let laps = abs(turned) / (2 * .pi)
        guard isPentagram ? abs(laps - 2) < 0.2 : abs(laps - 1) < 0.2 else { return nil }
        let radii = corners.map { $0.distance(to: center) }
        let outer: Double, inner: Double, first: Point2D
        if isOutline {
            let even = stride(from: 0, to: 10, by: 2).map { radii[$0] }, odd = stride(from: 1, to: 10, by: 2).map { radii[$0] }
            let a = even.reduce(0, +) / 5, b = odd.reduce(0, +) / 5
            guard max(a, b) > min(a, b) * 1.3 else { return nil }
            outer = max(a, b); inner = min(a, b); first = corners[a > b ? 0 : 1]
        } else {
            outer = radii.reduce(0, +) / 5; inner = outer * 0.382; first = corners[0]
        }
        // いちばん上に近い角を真上にそろえる。
        var start = atan2(first.y - center.y, first.x - center.x)
        let step = 2 * Double.pi / 5
        start += (((-.pi / 2) - start) / step).rounded() * step
        if abs(start + .pi / 2) < 12 * .pi / 180 { start = -.pi / 2 }
        let vertices = (0..<10).map { n -> Point2D in
            let r = n % 2 == 0 ? outer : inner, t = start + Double(n) * .pi / 5
            return center + Point2D(cos(t) * r, sin(t) * r)
        }
        return ShapeFit(kind: .star, vertices: vertices, error: 0)
    }

    // MARK: 点列の計算

    static func pathLength(_ p: [Point2D]) -> Double { p.indices.dropFirst().reduce(0) { $0 + p[$1].distance(to: p[$1 - 1]) } }

    static func resample(_ p: [Point2D], count: Int) -> [Point2D] {
        let total = pathLength(p)
        guard p.count > 1, total > 0 else { return p }
        let step = total / Double(count - 1)
        var out = [p[0]], carried = 0.0
        for i in 1..<p.count {
            let d = p[i].distance(to: p[i - 1])
            guard d > 0 else { continue }
            var at = step - carried
            while at <= d, out.count < count { out.append(p[i - 1] + (p[i] - p[i - 1]) * (at / d)); at += step }
            carried = d - (at - step)
        }
        while out.count < count { out.append(p[p.count - 1]) }
        return out
    }

    /// Ramer–Douglas–Peucker。
    static func simplify(_ p: [Point2D], tolerance: Double) -> [Point2D] {
        guard p.count > 2 else { return p }
        var keep = [Bool](repeating: false, count: p.count), stack = [(0, p.count - 1)]
        keep[0] = true; keep[p.count - 1] = true
        while let (a, b) = stack.popLast() {
            guard b - a > 1 else { continue }
            let far = ((a + 1)..<b).max { p[$0].distance(toSegment: p[a], p[b]) < p[$1].distance(toSegment: p[a], p[b]) }!
            if p[far].distance(toSegment: p[a], p[b]) > tolerance {
                keep[far] = true; stack.append((a, far)); stack.append((far, b))
            }
        }
        return p.indices.filter { keep[$0] }.map { p[$0] }
    }

    private static func meanDistance(_ p: [Point2D], polygon: [Point2D]) -> Double {
        p.reduce(0.0) { sum, q in
            sum + polygon.indices.map { q.distance(toSegment: polygon[$0], polygon[($0 + 1) % polygon.count]) }.min()!
        } / Double(p.count)
    }
}

extension ShapeFit {
    /// 直角でない四角形は、長方形ではなく多角形として返す。
    fileprivate func asQuadrilateral(_ corners: [Point2D]) -> ShapeFit {
        vertices == corners ? ShapeFit(kind: .polygon, vertices: corners, error: error) : self
    }
}

/// 書いた後に止めているか（hold-to-snap。§5.2）。
public struct HoldDetector: Sendable {
    /// 止める長さ（秒）
    public var duration: Double
    /// これより動いたら、止まっていないとみなす（画面の pt）
    public var slack: Double
    private var anchor: (point: Point2D, time: Double)?
    private var fired = false

    public init(duration: Double = 0.5, slack: Double = 3) { self.duration = duration; self.slack = slack }

    public mutating func reset() { anchor = nil; fired = false }
    /// - Returns: 止まって `duration` たったときに 1 回だけ真。動いていない間は点が来ないので、時計からも呼ぶ。
    public mutating func update(_ point: Point2D?, time: Double) -> Bool {
        if let point, anchor.map({ $0.point.distance(to: point) > slack }) ?? true { anchor = (point, time); fired = false; return false }
        guard let anchor, !fired, time - anchor.time >= duration else { return false }
        fired = true
        return true
    }
}
