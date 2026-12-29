import Foundation
import RSFormat
import Testing

@testable import RSCanvasCore

private func stroke(_ points: [(Double, Double)], width: (Int) -> Double = { _ in 2 }, opacity: Float = 1) -> StrokeRecord {
    let n = points.count, w = (0..<n).map { Float(width($0)) }, flat = [Float](repeating: 0, count: n)
    return StrokeRecord(sid: UUID(), inkType: "pen", color: [0, 0, 0, 1], createdAt: 0, x: points.map { Float($0.0) }, y: points.map { Float($0.1) },
                        time: (0..<n).map { Float($0) * 0.01 }, width: w, height: w, opacity: flat.map { _ in opacity }, force: flat, azimuth: flat, altitude: flat)
}
/// 符号付き面積（向きの確認も兼ねる）
private func area(_ p: [Point2D]) -> Double {
    p.indices.reduce(0) { s, i in let a = p[i], b = p[(i + 1) % p.count]; return s + (a.x * b.y - b.x * a.y) / 2 }
}

@Suite struct 線の輪郭 {
    @Test func まっすぐで同じ太さなら_2点の線になる() throws {
        let t = try #require(InkOutline.trace(stroke((0...20).map { (Double($0) * 5, 0) }, opacity: 0.5)))
        guard case .line(let p, let width) = t.shape else { Issue.record("線ではない"); return }
        #expect(p.count == 2 && p[0] == Point2D(0, 0) && abs(p[1].x - 100) < 1e-6 && abs(width - 2) < 1e-6 && t.opacity == 0.5)
    }

    @Test func 太さが変わると_面積の合う輪郭になる() throws {
        // 太さ 2 → 6 の、長さ 100 のくさび形。面積は 400 に、両端の半円を足したもの。
        let t = try #require(InkOutline.trace(stroke((0...50).map { (Double($0) * 2, 10) }, width: { 2 + Double($0) * 4 / 50 })))
        guard case .area(let p) = t.shape else { Issue.record("輪郭ではない"); return }
        let expected = 400 + Double.pi / 2 * (1 + 9)
        #expect(abs(abs(area(p)) - expected) < 6)
        #expect(p.map(\.x).min()! > -1.2 && p.map(\.x).max()! < 103.2)
        #expect(abs(p.map(\.y).max()! - 13) < 0.1)
    }

    @Test func 曲線は_元の円から離れない() throws {
        let circle = (0...64).map { i -> (Double, Double) in let a = Double(i) / 64 * 2 * .pi; return (50 + 40 * cos(a), 50 + 40 * sin(a)) }
        let t = try #require(InkOutline.trace(stroke(circle)))
        guard case .line(let p, _) = t.shape else { Issue.record("線ではない"); return }
        #expect(p.allSatisfy { abs(hypot($0.x - 50, $0.y - 50) - 40) < 0.2 })
        // 許す誤差 0.06 の折れ線には、弦の長さ 2√(2·40·0.06) ≒ 4.4 から、少なくとも 58 点が要る。その 2 倍までに収まること（間引く前は約 250 点）。
        #expect(p.count >= 58 && p.count <= 116)
    }

    @Test func 点と空の線() {
        #expect(InkOutline.trace(stroke([(5, 6)]))?.shape == .dot(Point2D(5, 6), radius: 1))
        #expect(InkOutline.trace(stroke([(5, 6), (5.01, 6)], width: { _ in 3 }))?.shape == .dot(Point2D(5, 6), radius: 1.5))
        #expect(InkOutline.trace(stroke([])) == nil)
        #expect(InkOutline.needsTexture("pencil") && !InkOutline.needsTexture("pen"))
    }
}

@Suite struct PDFの座標 {
    @Test(arguments: [0, 90, 180, 270, -90, 450]) func 行って戻ると_元の点になる(_ rotation: Int) {
        let s = PDFSpace(crop: Rect2D(10, 20, 600, 800), rotation: rotation)
        for p in [Point2D(10, 20), Point2D(610, 820), Point2D(123, 456)] {
            let v = s.toView(p)
            #expect(s.toPDF(v) == p)
            #expect((0...s.width).contains(v.x) && (0...s.height).contains(v.y))
        }
        let r = Rect2D(100, 200, 50, 30)
        #expect(s.toPDF(s.toView(r)) == r)
    }

    @Test func 時計回りに90度回すと_左下が左上に来る() {
        let s = PDFSpace(crop: Rect2D(0, 0, 600, 800), rotation: 90)
        #expect(s.width == 800 && s.height == 600)
        #expect(s.toView(Point2D(0, 0)) == Point2D(0, 0))
        // 元の左上は、右上に来る
        #expect(s.toView(Point2D(0, 800)) == Point2D(800, 0))
        #expect(PDFSpace(crop: Rect2D(0, 0, 600, 800), rotation: 0).toView(Point2D(0, 800)) == Point2D(0, 0))
    }

    @Test func 重なりの範囲() {
        #expect(Rect2D(0, 0, 10, 10).intersection(Rect2D(5, 6, 10, 10)) == Rect2D(5, 6, 5, 4))
        #expect(Rect2D(0, 0, 10, 10).intersection(Rect2D(20, 0, 1, 1)) == nil)
    }
}
