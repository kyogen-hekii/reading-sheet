import Foundation
import RSFormat
import Testing

@testable import RSCanvasCore

private func stroke(_ points: [Point2D], width: (Int) -> Double = { _ in 2 }, dash: InkDash?) -> StrokeRecord {
    let n = points.count, w = (0..<n).map { Float(width($0)) }, flat = [Float](repeating: 0, count: n)
    return StrokeRecord(sid: UUID(), inkType: "pen", color: [0, 0, 0, 1], dash: dash, createdAt: 0, x: points.map { Float($0.x) }, y: points.map { Float($0.y) },
                        time: (0..<n).map { Float($0) * 0.01 }, width: w, height: w, opacity: flat.map { _ in 1 }, force: flat, azimuth: flat, altitude: flat)
}
/// 長さ 100 の、水平な線
private let straight = (0...20).map { Point2D(Double($0) * 5, 0) }
private let circle = (0...64).map { i -> Point2D in let a = Double(i) / 64 * 2 * .pi; return Point2D(50 + 40 * cos(a), 50 + 40 * sin(a)) }

/// 水平な線の、描く区間（左端と右端の x。丸みは含まない）
private func spans(_ r: StrokeRecord) -> [ClosedRange<Double>] {
    InkOutline.traces(r).map { t in
        switch t.shape {
        case .dot(let p, _): p.x...p.x
        case .line(let p, _), .area(let p): p.map(\.x).min()!...p.map(\.x).max()!
        }
    }
}
private func isClose(_ a: [ClosedRange<Double>], _ b: [ClosedRange<Double>], _ tolerance: Double = 1e-3) -> Bool {
    a.count == b.count && zip(a, b).allSatisfy { abs($0.lowerBound - $1.lowerBound) < tolerance && abs($0.upperBound - $1.upperBound) < tolerance }
}

/// 非ゼロ規則での塗り（CGPath・PDF と同じ）。曲線は細かく刻む。
private func covers(_ mask: [SVGPath.Element], _ p: Point2D) -> Bool {
    var winding = 0, at = Point2D.zero, start = Point2D.zero
    func edge(_ a: Point2D, _ b: Point2D) {
        guard (a.y <= p.y) != (b.y <= p.y) else { return }
        if a.x + (p.y - a.y) / (b.y - a.y) * (b.x - a.x) > p.x { winding += b.y > a.y ? 1 : -1 }
    }
    for e in mask {
        switch e {
        case .move(let a): at = a; start = a
        case .line(let a): edge(at, a); at = a
        case .curve(let c, let d, let b):
            let a = at
            for k in 1...16 {
                let t = Double(k) / 16, u = 1 - t
                let next = a * (u * u * u) + c * (3 * u * u * t) + d * (3 * u * t * t) + b * (t * t * t)
                edge(at, next); at = next
            }
        case .quad: Issue.record("使っていない形")
        case .close: edge(at, start); at = start
        }
    }
    return winding != 0
}

@Suite struct 破線と点線 {
    @Test func 実線は1つの形のまま() {
        let r = stroke(straight, dash: nil)
        #expect(InkOutline.traces(r) == [InkOutline.trace(r)!])
        #expect(InkOutline.traces(stroke([], dash: InkDash([3, 3]))).isEmpty)
    }

    @Test func 描く長さとすき間が交互に並ぶ() {
        let r = stroke(straight, dash: InkDash([6, 4]))
        #expect(isClose(spans(r), (0..<10).map { Double($0) * 10...Double($0) * 10 + 6 }))
        #expect(InkOutline.traces(r).allSatisfy { if case .line(let p, let w) = $0.shape { p.count == 2 && abs(w - 2) < 1e-6 } else { false } })
        // 長短の組も、途中から始めるのも同じ規則。終わりは線の端で切れる
        #expect(isClose(spans(stroke(straight, dash: InkDash([30, 10, 5, 10], phase: 35))), [5...10, 20...50, 60...65, 75...100]))
    }

    @Test func 点線は丸い点になる() {
        let traces = InkOutline.traces(stroke(straight, dash: InkDash([0, 4])))
        #expect((25...26).contains(traces.count))
        for (n, t) in traces.enumerated() {
            guard case .dot(let p, let r) = t.shape else { Issue.record("点ではない"); return }
            #expect(abs(p.x - Double(n) * 4) < 1e-3 && p.y == 0 && abs(r - 1) < 1e-6)
        }
    }

    @Test func 曲がった線でも_曲線に沿って測る() {
        let traces = InkOutline.traces(stroke(circle, dash: InkDash([6, 4])))
        #expect((25...26).contains(traces.count))  // 円周 251
        for t in traces.dropLast() {
            guard case .line(let p, _) = t.shape else { Issue.record("線ではない"); return }
            let long = p.indices.dropFirst().reduce(0) { $0 + p[$1].distance(to: p[$1 - 1]) }
            #expect(abs(long - 6) < 0.05 && p.allSatisfy { abs($0.distance(to: Point2D(50, 50)) - 40) < 0.2 })
        }
    }

    @Test func 太さの変わる線は_その場所の太さで切れる() {
        // 太さ 2 → 6
        let r = stroke(straight, width: { 2 + Double($0) / 5 }, dash: InkDash([0, 25]))
        let radii = InkOutline.traces(r).compactMap { if case .dot(_, let r) = $0.shape { r } else { nil } }
        #expect(radii.count >= 4 && zip(radii, [1, 1.5, 2, 2.5]).allSatisfy { abs($0 - $1) < 0.05 })
        #expect(InkOutline.traces(stroke(straight, width: { 2 + Double($0) / 5 }, dash: InkDash([20, 5]))).allSatisfy { if case .area = $0.shape { true } else { false } })
    }

    @Test func 触れただけの点と_細かすぎる区切りは_区切らずに描く() {
        #expect(InkOutline.traces(stroke([Point2D(0, 0)], dash: InkDash([0, 4]))).map(\.shape) == [.dot(Point2D(0, 0), radius: 1)])
        let r = stroke(straight, dash: InkDash([0.001, 0.001]))
        #expect(InkOutline.traces(r) == [InkOutline.trace(r)!])
        #expect(InkOutline.dashMask(straight, widths: straight.map { _ in 2 }, dash: InkDash([0.001, 0.001])) == nil)
    }

    // MARK: PencilKit のマスク

    @Test(arguments: [InkDash([6, 4]), InkDash([0, 5]), InkDash([6, 4], phase: 3)]) func マスクは_描く所だけを見せる(_ dash: InkDash) throws {
        // 曲線の上の、始まりから長さ d の所。円は B スプラインの分だけ、制御点より少し内側（半径 39.94）を通る。
        let round = 40 * (1 - pow(2 * Double.pi / 64, 2) / 6)
        let lines: [(points: [Point2D], total: Double, at: (Double) -> Point2D)] = [
            (straight, 100, { Point2D($0, 0) }), (circle, 2 * .pi * round, { Point2D(50 + round * cos($0 / round), 50 + round * sin($0 / round)) }),
        ]
        for (points, total, at) in lines {
            let mask = try #require(InkOutline.dashMask(points, widths: points.map { _ in 2 }, dash: dash))
            for k in 0..<Int(total * 4) {
                let d = (Double(k) + 0.5) / 4, q = (d + Double(dash.phase)).truncatingRemainder(dividingBy: dash.period), on = Double(dash.pattern[0])
                // 描く区間は、端の丸みの分（半径 1）だけ外に出る。境目のすぐ近くは見ない。
                let outside = min(max(0, q - on), dash.period - q)
                if abs(outside - 1) < 0.1 || d > total - 1.2 || d < 1.2 { continue }
                #expect(covers(mask, at(d)) == (outside < 1), "\(d)")
            }
        }
    }

    @Test func マスクの両脇は_線より広い() throws {
        let mask = try #require(InkOutline.dashMask(straight, widths: straight.map { _ in 2 }, dash: InkDash([6, 4])))
        #expect(covers(mask, Point2D(3, 1.4)) && covers(mask, Point2D(3, -1.4)) && !covers(mask, Point2D(3, 1.6)))
        // 端は線の太さの丸。四角くは切れない
        #expect(covers(mask, Point2D(6.9, 0)) && !covers(mask, Point2D(6.9, 0.9)) && !covers(mask, Point2D(8, 0)))
    }

    @Test func 太い線の端も_丸く切れる() throws {
        let mask = try #require(InkOutline.dashMask(straight, widths: straight.map { _ in 24 }, dash: InkDash([30, 40])))
        for k in 0...20 {
            let a = Double(k) / 20 * .pi - .pi / 2, edge = Point2D(cos(a), sin(a))
            #expect(covers(mask, Point2D(30, 0) + edge * 11.9) && !covers(mask, Point2D(30.01, 0) + edge * 16))
        }
    }

    @Test func 線が交わる所でも_窓は打ち消し合わない() throws {
        // 8 の字
        let eight = (0...96).map { i -> Point2D in let a = Double(i) / 96 * 2 * .pi; return Point2D(50 + 40 * sin(a), 50 + 40 * sin(a) * cos(a)) }
        let half = InkOutline.length(of: eight, near: Point2D(50, 50)), total = InkOutline.length(of: eight, to: 96)
        #expect(half < 0.1 || abs(half - total / 2) < 0.5)
        // 点と長い線が、どちらも交点に重なるようにする
        let mask = try #require(InkOutline.dashMask(eight, widths: eight.map { _ in 4 }, dash: InkDash([0, Float(total / 2 - 10), 20, 20])))
        #expect(covers(mask, Point2D(50, 50)))
    }

    @Test func マスクは_SVGの文字列で往復する() throws {
        let mask = try #require(InkOutline.dashMask(circle, widths: circle.map { _ in 2 }, dash: InkDash([0, 5, 6, 4])))
        let again = try #require(SVGPath.parse(SVGPath.format(mask)))
        #expect(again.count == mask.count && covers(again, circle[0]))
    }

    // MARK: 部分消去で分けた線（§5.9）

    /// 後ろ側を切り出しても、区切りの位置が元の線からずれない。
    @Test(arguments: [3.0, 7.0, 13.0]) func 分けた後ろ側は_元の区切りを引き継ぐ(_ cut: Double) throws {
        let whole = stroke(straight, dash: InkDash([6, 4], phase: 1)), length = InkOutline.length(of: straight, to: cut)
        #expect(abs(length - cut * 5) < 1e-3)
        var rest = stroke(Array(straight[Int(cut)...]).map { $0 - Point2D(cut * 5, 0) }, dash: whole.dash?.advanced(by: length))
        let expected = spans(whole).filter { $0.upperBound > length }.map { max($0.lowerBound, length) - length...$0.upperBound - length }
        #expect(isClose(spans(rest), expected))
        rest.dash = whole.dash
        #expect(!isClose(spans(rest), expected))
    }

    @Test func 番号と場所のどちらからでも_長さが分かる() {
        for i in stride(from: 1.0, through: 63, by: 7.5) {
            let a = Double(i) / 64 * 2 * .pi, p = Point2D(50 + 40 * cos(a), 50 + 40 * sin(a))
            #expect(abs(InkOutline.length(of: circle, to: i) - 40 * a) < 0.5 && abs(InkOutline.length(of: circle, near: p) - 40 * a) < 0.5)
        }
        #expect(InkOutline.length(of: [Point2D(1, 1)], to: 0) == 0)
    }

    @Test func すき間だけが残ったら_見える所は無い() {
        let r = stroke([Point2D(0, 0), Point2D(1, 0), Point2D(2, 0)], dash: InkDash([6, 4], phase: 7))
        #expect(InkOutline.traces(r).isEmpty)
    }

    // MARK: 道具

    @Test func 線種の長さは_太さに比例する() {
        #expect(LineStyle.solid.dash(width: 2) == nil && LineStyle.dashed.dash(width: 2) == InkDash([5, 5]) && LineStyle.dotted.dash(width: 2) == InkDash([0, 4]))
        #expect(LineStyle.allCases.allSatisfy { $0.dash(width: 0)?.isValid ?? true })
        #expect(PenPreset.standard.allSatisfy { $0.dash == nil } && ToolState.akapenPreset.dash == nil)
    }

    @Test func 線種の無い設定も読め_知らない線種は実線になる() throws {
        var state = LaunchState()
        state.tool.presets[1].line = .dotted
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(LaunchState.self, from: data) == state)
        let old = Data(#"[{"ink":"pen","width":2.2,"color":[0,0,0,1]},{"ink":"pen","width":2.2,"color":[0,0,0,1],"line":"wavy"},{"ink":"pen","width":2.2,"color":[0,0,0,1],"line":"dashed"}]"#.utf8)
        #expect(try JSONDecoder().decode([PenPreset].self, from: old).map(\.line) == [.solid, .solid, .dashed])
    }
}
