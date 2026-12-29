import Foundation
import RSFormat
import Testing

@testable import RSCanvasCore

/// 手の震えに見立てた、決まった揺れを足す。
private func shaky(_ corners: [Point2D], closed: Bool, amount: Double = 1.2) -> [Point2D] {
    let p = closed ? corners + [corners[0]] : corners
    var out: [Point2D] = [], n = 0.0
    for i in 1..<p.count {
        for k in 0..<20 {
            let t = Double(k) / 20
            out.append(p[i - 1] + (p[i] - p[i - 1]) * t + Point2D(sin(n * 1.7) * amount, cos(n * 2.3) * amount)); n += 1
        }
    }
    return out + [p[p.count - 1]]
}
private func polygon(_ n: Int, _ r: Double = 60, _ start: Double = -.pi / 2) -> [Point2D] {
    (0..<n).map { Point2D(200 + cos(start + Double($0) * 2 * .pi / Double(n)) * r, 200 + sin(start + Double($0) * 2 * .pi / Double(n)) * r) }
}
private func ellipse(_ a: Double, _ b: Double, _ turn: Double = 0) -> [Point2D] {
    (0...60).map { n in
        let t = 0.3 + Double(n) / 60 * 2 * .pi
        return Point2D(200, 200) + Linear2D.rotation(turn).apply(Point2D(cos(t) * a + sin(Double(n) * 1.9), sin(t) * b + cos(Double(n) * 2.1)))
    }
}

@Suite struct 図形補正 {
    @Test func 七つの図形を見分ける() {
        #expect(ShapeRecognizer.recognize(shaky([Point2D(0, 0), Point2D(200, 60)], closed: false))?.kind == .line)
        #expect(ShapeRecognizer.recognize(shaky([Point2D(0, 0), Point2D(150, 0), Point2D(125, -18), Point2D(150, 0), Point2D(125, 18)], closed: false))?.kind == .arrow)
        #expect(ShapeRecognizer.recognize(shaky([Point2D(0, 0), Point2D(160, 0), Point2D(160, 90), Point2D(0, 90)], closed: true))?.kind == .rectangle)
        #expect(ShapeRecognizer.recognize(shaky(polygon(3), closed: true))?.kind == .triangle)
        #expect(ShapeRecognizer.recognize(shaky(polygon(6), closed: true))?.kind == .polygon)
        #expect(ShapeRecognizer.recognize(ellipse(80, 45))?.kind == .ellipse)
        #expect(ShapeRecognizer.recognize(ellipse(60, 60))?.kind == .ellipse)
        let five = polygon(5)
        #expect(ShapeRecognizer.recognize(shaky([0, 2, 4, 1, 3].map { five[$0] }, closed: true))?.kind == .star)
        let inner = polygon(5, 25, -.pi / 2 + .pi / 5)
        #expect(ShapeRecognizer.recognize(shaky((0..<5).flatMap { [five[$0], inner[$0]] }, closed: true))?.kind == .star)
    }
    @Test func 辺の途中から描き始めても長方形() throws {
        let p = [Point2D(70, 0), Point2D(160, 0), Point2D(160, 90), Point2D(0, 90), Point2D(0, 0)]
        let fit = try #require(ShapeRecognizer.recognize(shaky(p, closed: true)))
        #expect(fit.kind == .rectangle)
        let box = try #require(Rect2D(enclosing: fit.vertices))
        #expect(abs(box.width - 160) < 4 && abs(box.height - 90) < 4)
        // 水平にそろう
        #expect(abs(fit.vertices[0].y - fit.vertices[1].y) < 1e-9)
    }
    @Test func 角が丸くても長方形と三角形() throws {
        /// 角ごとに、両どなりの辺の `cut` の所を結んで面取りする。
        func rounded(_ p: [Point2D], _ cut: Double) -> [Point2D] {
            p.indices.flatMap { i -> [Point2D] in
                let a = p[(i + p.count - 1) % p.count], b = p[i], d = p[(i + 1) % p.count]
                return [b + (a - b) * (cut / a.distance(to: b)), b + (d - b) * (cut / d.distance(to: b))]
            }
        }
        let fit = try #require(ShapeRecognizer.recognize(shaky(rounded([Point2D(0, 0), Point2D(160, 0), Point2D(160, 90), Point2D(0, 90)], 16), closed: true, amount: 0.6)))
        #expect(fit.kind == .rectangle)
        let box = try #require(Rect2D(enclosing: fit.vertices))
        #expect(abs(box.width - 160) < 6 && abs(box.height - 90) < 6)
        #expect(ShapeRecognizer.recognize(shaky(rounded(polygon(3, 80), 14), closed: true, amount: 0.6))?.kind == .triangle)
        // もともと角の多いものは、角を減らさない
        #expect(ShapeRecognizer.recognize(shaky(polygon(6), closed: true))?.vertices.count == 6)
    }
    @Test func 傾いた長方形は傾いたまま_直角でない四角形は多角形() throws {
        let tilted = [Point2D(-80, -40), Point2D(80, -40), Point2D(80, 40), Point2D(-80, 40)].map { Linear2D.rotation(0.4).apply($0) }
        let fit = try #require(ShapeRecognizer.recognize(shaky(tilted, closed: true)))
        #expect(fit.kind == .rectangle)
        let angle = atan2(fit.vertices[1].y - fit.vertices[0].y, fit.vertices[1].x - fit.vertices[0].x)
        #expect(abs(angle - 0.4) < 0.05)
        #expect(ShapeRecognizer.recognize(shaky([Point2D(0, 0), Point2D(160, 0), Point2D(110, 90), Point2D(50, 90)], closed: true))?.kind == .polygon)
    }
    @Test func 文字や落書きは図形にしない() {
        // 「の」のような渦、「レ」、波線、小さすぎる点
        let spiral = (0...80).map { n in let t = Double(n) / 80 * 4.5 * .pi; return Point2D(cos(t) * (10 + Double(n)), sin(t) * (10 + Double(n))) }
        #expect(ShapeRecognizer.recognize(spiral) == nil)
        #expect(ShapeRecognizer.recognize(shaky([Point2D(0, 0), Point2D(0, 100), Point2D(40, 60)], closed: false)) == nil)
        #expect(ShapeRecognizer.recognize((0...80).map { Point2D(Double($0) * 2, sin(Double($0) / 6) * 25) }) == nil)
        #expect(ShapeRecognizer.recognize([Point2D(0, 0), Point2D(3, 2), Point2D(5, 5)]) == nil)
    }
    @Test func ほぼ水平な線はそろえる() throws {
        let fit = try #require(ShapeRecognizer.recognize(shaky([Point2D(0, 0), Point2D(200, 5)], closed: false, amount: 0.5)))
        #expect(abs(fit.vertices[0].y - fit.vertices[1].y) < 1e-9)
    }
    @Test func 図形の点列は角を通る() {
        let fit = ShapeFit(kind: .triangle, vertices: polygon(3)), path = fit.path()
        for v in fit.vertices { #expect(path.contains { $0.distance(to: v) < 1e-9 }) }
        #expect(path.first == path.last)
        #expect(ShapeFit(kind: .arrow, vertices: [Point2D(0, 0), Point2D(100, 0)]).path().contains { $0.distance(to: Point2D(100, 0)) < 1e-9 })
    }
    @Test func 止めて半秒で1回だけ知らせる() {
        var hold = HoldDetector()
        #expect(!hold.update(Point2D(0, 0), time: 0) && !hold.update(Point2D(20, 0), time: 0.4))
        #expect(!hold.update(nil, time: 0.8) && hold.update(Point2D(21, 1), time: 0.95) && !hold.update(nil, time: 1.5))
        #expect(!hold.update(Point2D(60, 0), time: 1.6) && hold.update(nil, time: 2.2))
    }
}

@Suite struct 描く一覧と書き出し {
    @Test func 意味ズームは_見出しと重要語を大きく_本文を線にする() {
        let items: [DisplayItem] = [
            .glyphs(.init(text: "蒸気圧", origin: Point2D(28, 30), width: 36, size: 12, emphasis: .heading, offsets: [0, 12, 24], starts: [0, 1, 2])),
            .glyphs(.init(text: "本文の行", origin: Point2D(28, 80), width: 38, size: 9.5)),
            .glyphs(.init(text: "限界", origin: Point2D(28, 110), width: 19, size: 9.5, emphasis: .keyword)),
            .line([Point2D(0, 0), Point2D(10, 0)], width: 1, dash: [], arrow: false, .rule),
        ]
        let out = SemanticZoom.reduce(items, scale: 0.8)
        let spans = out.compactMap { if case .glyphs(let g) = $0 { g } else { nil } }
        #expect(spans.map(\.text) == ["蒸気圧", "限界"])
        #expect(spans.allSatisfy { $0.size * 0.8 >= 13 - 1e-9 })
        #expect(spans[0].offsets[2] == 24 * spans[0].size / 12)
        #expect(out.contains { if case .fill(_, _, .placeholder) = $0 { true } else { false } })
    }
    @Test func 大きくした文字どうしは重ならない() {
        let items = (0..<40).map { DisplayItem.glyphs(.init(text: "語\($0)", origin: Point2D(28, 20 + Double($0) * 14), width: 20, size: 9.5, emphasis: .keyword)) }
        let boxes = SemanticZoom.reduce(items, scale: 0.5).compactMap { item -> Rect2D? in
            if case .glyphs(let g) = item { Rect2D(g.origin.x, g.origin.y - g.size, g.width, g.size * 1.2) } else { nil }
        }
        #expect(boxes.count > 1 && boxes.count < 40)
        for i in boxes.indices { for j in boxes.indices where j > i { #expect(!boxes[i].intersects(boxes[j])) } }
        // いちばん上の章題も、リージョンの上端で切れない
        #expect(boxes.allSatisfy { $0.y >= -1e-9 })
    }
    @Test func 暗い紙でも読める_コントラスト() {
        for tone in PaperTone.allCases {
            for paint in [Paint.text, .secondary, .accent, .voice, .link] {
                #expect(tone.color(paint).contrast(with: tone.paper) >= 4.5, "\(tone) \(paint)")
                #expect(tone.color(paint).contrast(with: tone.color(.cardFill)) >= 4.5, "\(tone) \(paint) カードの上")
            }
        }
    }
    @Test func ページは行の途中で切れず_全体を覆う() {
        let lines = (0..<300).map { Rect2D(28, Double($0) * 17 + 3, 500, 14) }
        let pages = Pagination.pages(height: 5103, pageHeight: 842, solids: lines)
        #expect(pages.first?.lowerBound == 0 && pages.last?.upperBound == 5103)
        for (a, b) in zip(pages, pages.dropFirst()) {
            #expect(a.upperBound == b.lowerBound && a.upperBound - a.lowerBound <= 842)
            #expect(!lines.contains { $0.y < a.upperBound && $0.maxY > a.upperBound })
        }
    }
    @Test func 切れ目が無ければページの高さで切る() {
        let wall = (0..<100).map { Rect2D(0, Double($0) * 50, 100, 60) }
        #expect(Pagination.pages(height: 2000, pageHeight: 842, solids: wall).map(\.upperBound) == [842, 1684, 2000])
        #expect(Pagination.pages(height: 500, pageHeight: 842, solids: []) == [0..<500])
        #expect(Pagination.pages(height: 0, pageHeight: 842, solids: []) == [])
    }
}

@Suite struct 起動用キャッシュ {
    @Test func 近い順に上限まで残し_元の順で返す() {
        let bounds = (0..<100).map { Rect2D(0, Double($0) * 50, 10, 10) }
        let viewport = Rect2D(0, 2000, 300, 500)  // 前後 1 画面分: 1500〜3000
        let all = BootstrapMeta.select(bounds, viewport: viewport)
        #expect(all.first == 30 && all.last == 60)
        let few = BootstrapMeta.select(bounds, viewport: viewport, limit: 5)
        #expect(few == [43, 44, 45, 46, 47])
    }
    @Test func 壊れていれば使わない() throws {
        let meta = BootstrapMeta(sheetID: "s", rid: "r", eid: nil, offset: Point2D(0, 10), regionTop: 0, scale: 2, viewWidth: 744, viewHeight: 1133,
                                 watermark: ["d/s": 3], sids: [UUID()], files: [.init(name: "frame.png", sha256: "aa")])
        let again = try JSONDecoder().decode(BootstrapMeta.self, from: JSONEncoder().encode(meta))
        #expect(again == meta && again.isUsable(strokeCount: 1) { _ in "aa" })
        #expect(!again.isUsable(strokeCount: 2) { _ in "aa" } && !again.isUsable(strokeCount: 1) { _ in "bb" } && !again.isUsable(strokeCount: 1) { _ in nil })
    }
    @Test func 道具で_要るキャンバスが決まる() {
        var tool = ToolState()
        #expect(!tool.needsMarkerCanvas && !tool.isTrackedByStage)
        tool.preset = 3; #expect(tool.needsMarkerCanvas && !tool.isTrackedByStage)
        tool.mode = .eraser; #expect(tool.needsMarkerCanvas && tool.isTrackedByStage)
        tool.mode = .akapen; #expect(!tool.needsMarkerCanvas && !tool.isTrackedByStage)
        tool.mode = .pointing; #expect(!tool.needsMarkerCanvas && tool.isTrackedByStage)
    }
    @Test func 同じ行のマーカーは同じ描画グループ() {
        var groups = MarkerGroups()
        let a = groups.assign(bounds: Rect2D(0, 0, 50, 12), color: [1, 1, 0, 1], time: 0)
        #expect(groups.assign(bounds: Rect2D(40, 2, 50, 12), color: [1, 1, 0, 1], time: 2) == a)
        #expect(groups.assign(bounds: Rect2D(40, 20, 50, 12), color: [1, 1, 0, 1], time: 3) != a)
        let b = groups.assign(bounds: Rect2D(0, 40, 50, 12), color: [1, 1, 0, 1], time: 4)
        #expect(groups.assign(bounds: Rect2D(0, 40, 50, 12), color: [0, 1, 0, 1], time: 5) != b)
    }
}
