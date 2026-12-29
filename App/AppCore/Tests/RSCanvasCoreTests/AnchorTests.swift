import Foundation
import RSFormat
import Testing

@testable import RSCanvasCore

/// 10pt 角の文字を並べた、版のあるリージョン。
///
///     y 0–30   見出し帯
///     y 30–90  b1: 本文 2 行（30–44、50–64）
///     y 100–200 b2: 図（枠 200–300 × 100–200）
///     y 210–240 b3（親）、b3a・b3b（左右に並ぶ子）
///     y 260–300 拾い帯、300– 自由領域
func sampleRegion(_ rid: String = "r-ch01", eid: String? = "e1", objects: [RegionScene.Object] = []) -> RegionScene {
    func line(_ text: String, from: Int, y: Double) -> RegionScene.Line {
        .init(frame: Rect2D(28, y, Double(text.unicodeScalars.count) * 10, 14),
              cells: text.unicodeScalars.indices.enumerated().map { n, _ in .init(index: from + n, end: from + n + 1, x: 28 + Double(n) * 10, width: 10) })
    }
    let blocks: [RegionScene.Block] = [
        .init(bid: "b1", kind: "p", frame: Rect2D(28, 30, 539, 60), text: "飽和蒸気圧は温度で決まる値", lines: [line("飽和蒸気圧は温", from: 0, y: 30), line("度で決まる値", from: 7, y: 50)]),
        .init(bid: "b2", kind: "fig", frame: Rect2D(28, 100, 539, 100), figure: Rect2D(200, 100, 100, 100)),
        .init(bid: "b3", kind: "pair", frame: Rect2D(28, 210, 539, 30)),
        .init(bid: "b3a", kind: "pair.left", parent: "b3", frame: Rect2D(28, 210, 260, 30)),
        .init(bid: "b3b", kind: "pair.right", parent: "b3", frame: Rect2D(300, 210, 260, 30)),
    ]
    return RegionScene(
        rid: rid, eid: eid, width: 595, height: 700,
        bands: [.head: Rect2D(0, 0, 595, 30), .picks: Rect2D(0, 260, 595, 40), .margin: Rect2D(0, 300, 595, 0), .free: Rect2D(0, 300, 595, 400)],
        blocks: eid == nil ? [] : blocks, objects: objects)
}

func item(_ box: Rect2D, marker: Bool = false, start: Double = 100, end: Double = 101) -> WriteAnchor.Item {
    .init(origin: box.origin, bounds: box, isMarker: marker, start: start, end: end)
}

@Suite struct 付き先の決め方 {
    @Test func 図の中は図に付く() {
        let a = WriteAnchor.decide(item(Rect2D(240, 140, 20, 20)), in: sampleRegion())
        guard case .block(_, "e1", "b2", _, _, let f?) = a.target else { Issue.record("\(a)"); return }
        #expect(f.u == 0.4 && f.v == 0.4 && f.fw == 100)
    }

    @Test func 貼った画像の中は画像に付き_ほかのカードの中はカードに付く() {
        let image = RegionScene.Object(oid: UUID(), kind: "image", frame: Rect2D(100, 400, 200, 100))
        let card = RegionScene.Object(oid: UUID(), kind: "qa", frame: Rect2D(100, 520, 200, 100))
        let region = sampleRegion(objects: [image, card])
        let onImage = WriteAnchor.decide(item(Rect2D(150, 425, 20, 20)), in: region)
        #expect(onImage.target == .object(oid: image.oid, dx: 50, dy: 25, figure: .init(u: 0.25, v: 0.25, fw: 200)))
        let onCard = WriteAnchor.decide(item(Rect2D(150, 540, 20, 20)), in: region)
        #expect(onCard.target == .object(oid: card.oid, dx: 50, dy: 20, figure: nil))
        #expect(WriteAnchor.decide(item(Rect2D(150, 540, 20, 20)), in: region, excluding: [card.oid]).rid == "r-ch01")
    }

    @Test func マーカーは重なった語に付く() {
        // 2〜4 文字目（和蒸気）の上
        let a = WriteAnchor.decide(item(Rect2D(39, 31, 28, 12), marker: true), in: sampleRegion())
        guard case .text(_, _, "b1", let r, let q, let dx, let dy) = a.target else { Issue.record("\(a)"); return }
        #expect(r == 1..<4 && q == "和蒸気" && dx == 1 && dy == 1)
    }

    @Test func 行のすぐ下の横線は_その行の語に付く() {
        // 1 行目（30–44）の下 3pt。2 行目（50–64）ではない
        let a = WriteAnchor.decide(item(Rect2D(28, 46, 50, 2)), in: sampleRegion())
        guard case .text(_, _, "b1", let r, let q, _, _) = a.target else { Issue.record("\(a)"); return }
        #expect(r == 0..<5 && q == "飽和蒸気圧")
        // 6pt より下で、文字にも重ならない横線は、ブロックに付く
        let far = WriteAnchor.decide(item(Rect2D(28, 72, 50, 2)), in: sampleRegion())
        #expect(far.target == .block(rid: "r-ch01", eid: "e1", bid: "b1", dx: 0, dy: 42, figure: nil))
    }

    @Test func ブロックの横の余白は_近い要素に付く() {
        let left = WriteAnchor.decide(item(Rect2D(4, 215, 10, 10)), in: sampleRegion())
        let right = WriteAnchor.decide(item(Rect2D(575, 215, 10, 10)), in: sampleRegion())
        #expect(left.target == .block(rid: "r-ch01", eid: "e1", bid: "b3a", dx: -24, dy: 5, figure: nil))
        #expect(right.target == .block(rid: "r-ch01", eid: "e1", bid: "b3b", dx: 275, dy: 5, figure: nil))
    }

    @Test func 版が無ければ帯に付く() {
        let region = sampleRegion(eid: nil)
        #expect(WriteAnchor.decide(item(Rect2D(40, 270, 10, 10)), in: region).target == .region(rid: "r-ch01", band: .picks, x: 40, y: 10, eid: nil))
        #expect(WriteAnchor.decide(item(Rect2D(40, 350, 10, 10)), in: region).target == .region(rid: "r-ch01", band: .free, x: 40, y: 50, eid: nil))
        // リージョンの下の端の外
        #expect(WriteAnchor.decide(item(Rect2D(40, 900, 10, 10)), in: region).target == .region(rid: "r-ch01", band: .free, x: 40, y: 600, eid: nil))
    }

    @Test func 続けて書いた線は同じ付き先() {
        let region = sampleRegion()
        let first = item(Rect2D(240, 180, 20, 15), start: 100, end: 101)
        let a = WriteAnchor.decide(first, in: region)
        let previous = WriteAnchor.Previous(rid: region.rid, anchor: a, bounds: first.bounds, end: first.end)
        // 図の枠の外（y 200 より下）に出ても、近くですぐ書けば図に付いたまま
        let next = item(Rect2D(240, 205, 20, 4), start: 101.5, end: 102)
        guard case .block(_, _, "b2", _, _, let f?) = WriteAnchor.decide(next, in: region, previous: previous).target else { Issue.record(); return }
        #expect(abs(f.v - 1.05) < 1e-9)
        // 時間があくか、離れていれば、あらためて決める
        let late = item(next.bounds, start: 104, end: 105)
        #expect(WriteAnchor.decide(late, in: region, previous: previous).target != WriteAnchor.decide(next, in: region, previous: previous).target)
        let away = item(Rect2D(400, 120, 10, 10), start: 101.5, end: 102)
        guard case .block(_, _, "b2", _, _, nil) = WriteAnchor.decide(away, in: region, previous: previous).target else { Issue.record(); return }
    }

    @Test func どの付き先でも_解き直すと元の位置に戻る() {
        let image = RegionScene.Object(oid: UUID(), kind: "image", frame: Rect2D(100, 400, 200, 100))
        let scene = SheetScene(regions: [sampleRegion("r-a", eid: nil), sampleRegion("r-ch01", objects: [image])])
        let region = scene.region("r-ch01")!
        var random = SystemRandomNumberGenerator()
        for _ in 0..<400 {
            let box = Rect2D(.random(in: -5...590, using: &random), .random(in: -5...760, using: &random), .random(in: 0.5...60, using: &random), .random(in: 0.5...20, using: &random))
            let anchor = WriteAnchor.decide(item(box, marker: Bool.random()), in: region)
            let placed = Placement.resolve(anchor, scene)
            #expect(placed?.rid == "r-ch01" && placed?.scale == 1)
            #expect(placed.map { $0.origin.distance(to: box.origin) < 1e-9 } == true, "\(anchor)")
        }
    }
}

@Suite struct シートの積み重ね {
    @Test func 位置と点の対応() {
        var scene = SheetScene(regions: [sampleRegion("a"), sampleRegion("b"), sampleRegion("c")])
        #expect(scene.tops == [0, 724, 1448] && scene.height == 2148)
        #expect(scene.region(atY: -10)?.rid == "a" && scene.region(atY: 710)?.rid == "a" && scene.region(atY: 724)?.rid == "b" && scene.region(atY: 9999)?.rid == "c")
        #expect(scene.locate(Point2D(5, 730))?.local == Point2D(5, 6))
        var tall = sampleRegion("a"); tall.height = 1000
        scene.replace(tall)
        #expect(scene.top(of: "b") == 1024)
    }
    @Test func 点にある文字と図() {
        let r = sampleRegion()
        #expect(r.hitTest(Point2D(45, 35)) == PrintHit(bid: "b1", character: 1, isFigure: false))
        #expect(r.hitTest(Point2D(250, 150)) == PrintHit(bid: "b2", character: nil, isFigure: true))
        #expect(r.hitTest(Point2D(40, 220))?.bid == "b3a")
        #expect(r.hitTest(Point2D(40, 500)) == nil)
    }
}
