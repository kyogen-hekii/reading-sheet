import Foundation
import RSFormat
import Testing

@testable import RKSheet

@Suite("リージョンと周回") struct StructureTests {
    private func rids(_ state: SheetState) -> [String] { state.regions.map(\.rid) }

    @Test func 見出しと章と付録を本の順に作りもう一度呼んでも増えない() {
        let desk = Desk()
        #expect(rids(desk.state) == ["r-header", "r-ch01", "r-ch02", "r-ch03", "r-appendix"])
        #expect(desk.state.regions.map(\.kind) == ["header", "chapter", "chapter", "chapter", "appendix"])
        #expect(desk.state.region("r-ch02")?.title == "第2章")
        #expect(desk.state.region("r-ch02")?.chapterID == "ch02")
        #expect(SheetStructure.missingRegions(outline(), in: desk.state).isEmpty)
    }

    @Test func 二台で同時に作っても一つずつになる() {
        let a = Desk(), b = Desk(device: "mac-0badc0de")
        let merged = Replay.apply(a.state, b.log), other = Replay.apply(b.state, a.log)
        #expect(rids(merged) == rids(a.state))
        #expect(rids(merged) == rids(other))
    }

    @Test func 増えた章は前の章のすぐ後ろに入りなくなった章は残る() {
        let desk = Desk()
        var changed = outline()
        changed.chapters.insert(.init(id: "ch01b", title: "補章"), at: 1)
        changed.chapters.removeLast()
        desk.write(SheetStructure.missingRegions(changed, in: desk.state), automatic: true)
        #expect(rids(desk.state) == ["r-header", "r-ch01", "r-ch01b", "r-ch02", "r-ch03", "r-appendix"])
    }

    @Test func 並べ替えた後に増えた章も前の章に続く() {
        let desk = Desk()
        // 第 1 章を付録の後ろへ
        let last = desk.state.regions.last!.order
        desk.write([.regionSet(rid: "r-ch01", path: "order", value: .string(FractionalIndex.between(last, nil)!))])
        var changed = outline()
        changed.chapters.insert(.init(id: "ch01b", title: "補章"), at: 1)
        desk.write(SheetStructure.missingRegions(changed, in: desk.state), automatic: true)
        #expect(rids(desk.state) == ["r-header", "r-ch02", "r-ch03", "r-appendix", "r-ch01", "r-ch01b"])
    }

    /// 2 台が別々に足して同じ順序の値になっていても、その間に入れようとして止まらない。
    @Test func 同じ順序の値が並んでいても足せる() {
        let desk = Desk()
        let order = desk.state.region("r-ch01")!.order
        desk.write([.regionSet(rid: "r-ch02", path: "order", value: .string(order))])
        var changed = outline()
        changed.chapters.insert(.init(id: "ch01b", title: "補章"), at: 1)
        desk.write(SheetStructure.missingRegions(changed, in: desk.state), automatic: true)
        #expect(rids(desk.state) == ["r-header", "r-ch01", "r-ch02", "r-ch01b", "r-ch03", "r-appendix"])
    }

    @Test func 章の番号と次の章は隠した章を飛ばす() {
        let desk = Desk()
        #expect(SheetStructure.chapterIndex(of: "r-ch03", in: desk.state) == 3)
        #expect(SheetStructure.chapterIndex(of: "r-header", in: desk.state) == nil)
        desk.write([.regionSet(rid: "r-ch02", path: "hidden", value: true)])
        #expect(SheetStructure.chapterIndex(of: "r-ch03", in: desk.state) == 2)
        #expect(SheetStructure.chapter(after: "r-ch01", in: desk.state)?.rid == "r-ch03")
        #expect(SheetStructure.chapter(after: "r-ch02", in: desk.state)?.rid == "r-ch03")
        #expect(SheetStructure.chapter(after: "r-header", in: desk.state)?.rid == "r-ch01")
        #expect(SheetStructure.chapter(after: "r-ch03", in: desk.state) == nil)
    }

    @Test func 周回の種類の既定は通しと詰めと再収穫() throws {
        let desk = Desk()
        #expect(try SheetStructure.startLap(1, in: desk.state) == .lapStart(lap: 1, kind: "pass"))
        #expect(try SheetStructure.startLap(2, in: desk.state) == .lapStart(lap: 2, kind: "deepen"))
        #expect(try SheetStructure.startLap(3, in: desk.state) == .lapStart(lap: 3, kind: "reharvest"))
        #expect(try SheetStructure.startLap(4, kind: .deepen, in: desk.state) == .lapStart(lap: 4, kind: "deepen"))
    }

    @Test func 前の周回には戻せないが今の周回の種類は変えられる() throws {
        let desk = Desk()
        desk.write([.lapStart(lap: 2, kind: "deepen")])
        #expect(throws: SheetError.lapNotAhead(current: 2, requested: 1)) { try SheetStructure.startLap(1, in: desk.state) }
        desk.write([try SheetStructure.startLap(2, kind: .reharvest, in: desk.state)])
        #expect(desk.state.currentLap?.number == 2)
        #expect(desk.state.currentLap?.kind == "reharvest")
        #expect(throws: SheetError.lapNotAhead(current: 0, requested: 0)) { try SheetStructure.startLap(0, in: SheetState()) }
    }

    @Test func 目次は番号の順に並べ壊れた本は受け取らない() throws {
        let found = try BookOutline(bookJSON: bookJSON(chapters: [2, 1, 3]).serialized())
        #expect(found.chapters.map(\.id) == ["ch01", "ch02", "ch03"])
        #expect(found.title == "定量分析")
        #expect(throws: SheetError.self) { try BookOutline(bookJSON: Data(#"{"format":"kocr-note/1"}"#.utf8)) }
        #expect(throws: (any Error).self) { try BookOutline(bookJSON: Data("{".utf8)) }
    }

    @Test(arguments: [
        ("kocr://b0042/b/41-3", at("41-3")), ("kocr://b0042/fig/f0041-1", fig("f0041-1")), ("kocr://b0042/ch/ch03", .chapter(book: book, id: "ch03")),
        ("rs://sheet/6ee32fc4-42a7-5ecc-ba10-658dbdeea3d1/r/r-ch03/b/b2?e=e-1", .printed(sheet: RSID.namespace, rid: "r-ch03", bid: "b2", eid: "e-1")),
        ("rs://sheet/6ee32fc4-42a7-5ecc-ba10-658dbdeea3d1/r/r-ch03/b/b2", .printed(sheet: RSID.namespace, rid: "r-ch03", bid: "b2", eid: nil)),
        ("obj:6ee32fc4-42a7-5ecc-ba10-658dbdeea3d1", .object(RSID.namespace)),
        ("kocr://b0042/page/41", .other("kocr://b0042/page/41")), ("https://example.com/b/1", .other("https://example.com/b/1")), ("", .other("")),
        ("kocr://b0042/b/", .other("kocr://b0042/b/")), ("obj:x", .other("obj:x")),
    ]) func 参照の文字列は行って戻る(_ text: String, _ ref: SourceRef) {
        #expect(SourceRef(text) == ref)
        #expect(ref.description == text)
    }

    @Test func 画像実体に固定した図も出典の図として読む() {
        #expect(SourceRef("kocr://b0042/fig/f0041-1#sha256=" + String(repeating: "a", count: 64)) == fig("f0041-1"))
    }

    @Test func 拾いとオブジェクトの書き方の違いは同じものを指す() {
        let id = RSID.namespace
        #expect(SourceRef("pick:" + id.rsString) == .object(id))
        #expect(SourceRef("rs://sheet/\(id.rsString)/o/\(id.rsString)") == .object(id))
    }
}
