import XCTest
@testable import RKTypeset

final class RegionTests: XCTestCase {
    private let picks = [PickItem("p1", .term, text: "飽和蒸気圧"), PickItem("p2", .term, text: "状態図"), PickItem("q1", .card, size: Size(539, 80)),
                         PickItem("p3", .passage, text: String(repeating: "液体が蒸発できる圧力には限界がある。", count: 20)), PickItem("p4", .figure, text: "図", size: Size(400, 300))]

    func testBandsStackInOrder() throws {
        let l = layout(try all20(), resources: sampleResources)
        let r = assembleRegion(RegionInput(rid: "r-ch03", head: Head(num: "3", style: .boxed, text: "蒸気圧"), laps: 2, hasAudio: true, print: l, picks: picks, marginExtent: 40, freeExtent: 300))
        let bands = [r.head, r.print, r.picks, r.margin, r.free]
        for (a, b) in zip(bands, bands.dropFirst()) { XCTAssertEqual(b.y - a.maxY, Styles.provisional.region.bandGap) }
        XCTAssertEqual(r.print.h, l.height); XCTAssertEqual(r.margin.h, 40); XCTAssertEqual(r.free.h, 300); XCTAssertEqual(r.height, r.free.maxY)
        XCTAssertEqual(r.badges.count, 3); XCTAssertEqual(r.headLines.first?.runs.first?.text, "蒸気圧")
        XCTAssertEqual(r.origin(of: .free), Point(0, r.free.y)); XCTAssertEqual(r.origin(of: nil), Point(0, 0))
    }

    /// 1 周目: 版が無いリージョンは、見出し帯・拾い帯・自由領域だけで組む。
    func testFirstLap() {
        let r = assembleRegion(RegionInput(rid: "r-ch03", head: Head(num: "3", style: .boxed, text: "蒸気圧"), picks: picks))
        XCTAssertEqual(r.print.h, 0); XCTAssertEqual(r.margin.h, 0); XCTAssertEqual(r.free.h, 0)
        XCTAssertEqual(r.height, r.picks.maxY, "中身の無い自由領域で高さを伸ばさない")
        let grown = assembleRegion(RegionInput(rid: "r-ch03", head: Head(num: "3", style: .boxed, text: "蒸気圧"), picks: picks, freeExtent: 80))
        XCTAssertEqual(grown.free.h, 80)
        let f = Dictionary(uniqueKeysWithValues: r.pickFrames.map { ($0.oid, $0) })
        XCTAssertEqual(f["p1"]!.frame.y, f["p2"]!.frame.y, "用語は横に並ぶ")
        XCTAssertGreaterThan(f["q1"]!.frame.y, f["p2"]!.frame.maxY); XCTAssertEqual(f["q1"]!.frame.h, 80)
        XCTAssertEqual(f["p3"]!.lines.count, 3, "文は 3 行まで")
        XCTAssertNil(f["q1"]!.badge); XCTAssertNotNil(f["p3"]!.badge)
        for (n, a) in r.pickFrames.enumerated() {
            XCTAssertTrue(a.frame.y >= r.picks.y && a.frame.maxY <= r.picks.maxY && a.frame.maxX <= 567)
            for t in a.lines { XCTAssertEqual(a.frame.union(t.frame), a.frame, a.oid) }
            for b in r.pickFrames.dropFirst(n + 1) { XCTAssertGreaterThan(a.frame.distance(to: b.frame), 0) }
        }
    }

    func testRegionsAreStackedWith24pt() throws {
        let a = assembleRegion(RegionInput(rid: "r-a", freeExtent: 200)), b = assembleRegion(RegionInput(rid: "r-b", picks: picks))
        let s = stackRegions([a, b, a])
        XCTAssertEqual(s.regions.map(\.y), [0, a.height + 24, a.height + b.height + 48])
        XCTAssertEqual(s.height, 2 * a.height + b.height + 48)
        XCTAssertEqual(try RSJSON.encode(assembleRegion(RegionInput(rid: "r-b", picks: picks))), try RSJSON.encode(b))
    }

    func testStylesFile() throws {
        let (s, issues) = try Styles.load(Data(#"{"format":"rs-styles/1","text":{"body":{"size":10}},"figure":{"max_height":300,"x":1}}"#.utf8))
        XCTAssertEqual(s.text.body.size, 10); XCTAssertEqual(s.figure.maxHeight, 300); XCTAssertEqual(s.text.body.leading, 1.7)
        XCTAssertEqual(issues.map(\.code), ["styles.key"])
        let (same, none) = try Styles.load(Styles.provisional.encoded())
        XCTAssertEqual(same, .provisional); XCTAssertEqual(none, [])
        for bad in [#"{"format":"x"}"#, #"{"format":"rs-styles/1","text":{"body":{"size":"大"}}}"#, #"{"format":"rs-styles/1","page":{"width":10}}"#, #"{"format":"rs-styles/1","text":{"body":{"size":0}}}"#] {
            XCTAssertThrowsError(try Styles.load(Data(bad.utf8)), bad)
        }
    }
}
