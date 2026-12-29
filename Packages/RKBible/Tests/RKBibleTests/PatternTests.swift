import XCTest
import RKTypeset
@testable import RKBible
import struct RKBible.Pattern  // macOS の MacTypes.h にも同じ名前がある

final class PatternTests: XCTestCase {
    // MARK: 初期在庫

    func testInitialInventory() throws {
        let (c, issues) = try PatternCollection.initialInventory()
        XCTAssertEqual(issues, [])
        let ids = c.entries.map { e -> String in if case .handout(let h) = e.pattern.origin { h.candidateId } else { "-" } }
        XCTAssertEqual(ids, (1...20).map { $0 < 10 ? "C0\($0)" : "C\($0)" })
        // 全部登録済み。版の写し（revisions/1.json）が欠けるか食い違えば、issues に出る
        XCTAssertEqual(c.activeRevs, Dictionary(uniqueKeysWithValues: c.entries.map { ($0.pattern.id, 1) }))
        for e in c.entries { XCTAssertEqual(c.entry(PatternRef(id: e.pattern.id, rev: 1)), e, "版の写しが今の版と同じ") }
    }

    /// 骨格はプレースホルダのまま組める（§7.6 のプレビュー）。使う要素も、表の要素から外れない。
    func testInventorySkeletonsCanBeLaidOut() throws {
        for e in try PatternCollection.initialInventory().0.entries {
            let blocks = e.skeleton.blocks.map(\.block)
            let l = layout(PrintDoc(eid: "preview", rid: "r", chapterID: nil, sections: [Section(sid: "s", blocks: blocks)]))
            XCTAssertGreaterThan(l.height, 0, e.pattern.name)
            XCTAssertTrue(l.issues.allSatisfy { $0.code == "figure.size" }, "\(e.pattern.name) \(l.issues)")
            for b in l.blocks { XCTAssertLessThanOrEqual(b.frame.maxX, 567, e.pattern.name) }
        }
    }

    // MARK: 設計書の JSON

    func testDesignExamples() throws {
        let handout = #"""
        {"format":"rs-pattern/1","id":"pt-20261229-a1b2","name":"場合分け＋各ケースの右図","level":"section","rev":3,"status":"active",
         "origin":{"kind":"handout","doc":"handout1-juku.pdf","doc_sha256":"00","page":3,"bbox":[40,210,610,700],
                   "uri":"rs://origin/handout1-juku.pdf#page=3&bbox=40,210,610,700","candidate_id":"C06",
                   "registered_at":"2026-12-29T10:02:11+09:00","registered_by":"ipad-3fa1c2d0"},
         "description":"条件で結論が分かれる内容","elements":["E7","E4","E2"],"skeleton":"skeleton.json","example":"example.png",
         "when":{"book_types":[],"lap_kinds":["deepen","reharvest"],"signals":["条件によって結論が分かれる記述がある"],"note":"出所は高校化学"},
         "stats":{"offered":12,"used":7,"adopted":6,"akapen_marks":4,"last_used_at":"2027-01-03T21:10:00+09:00"},
         "parents":[],"superseded_by":null,
         "changelog":[{"rev":1,"at":"2026-12-29T10:02:11+09:00","by":"user","reason":"初期在庫として登録"},
                      {"rev":2,"at":"2027-01-02T11:02:00+09:00","by":"akapen","reason":"右の図を M から L に","proposal":"pp-20270102-0007","cases":["cs-20270102-0003"]},
                      {"rev":3,"at":"2027-01-03T09:40:00+09:00","by":"user","reason":"適用条件に reharvest を追加"}]}
        """#
        let p = try PatternJSON.decode(Pattern.self, Data(handout.utf8))
        XCTAssertEqual(p.problems(), [])
        guard case .handout(let h) = p.origin else { return XCTFail() }
        XCTAssertEqual(h.docSha256, "00"); XCTAssertEqual(h.bbox, Rect(40, 210, 610, 700)); XCTAssertEqual(p.stats.akapenMarks, 4)
        XCTAssertEqual(p.changelog[1].cases, ["cs-20270102-0003"])
        XCTAssertEqual(try PatternJSON.decode(Pattern.self, PatternJSON.encode(p)), p)
        XCTAssertTrue(String(decoding: try PatternJSON.encode(p), as: UTF8.self).contains(#""doc_sha256""#))

        let sheet = #"{"kind":"sheet","book_id":"b0042","book_title":"…","sheet_id":"6b0e","lap":2,"lap_kind":"deepen","rid":"r-ch03","eid":"e-20270102-101530-ch03-q7m2","bids":["b4","b5","b6"],"sids":["0b6c"],"oids":["9d21"],"bbox":[28,640,539,420],"uri":"rs://sheet/6b0e/r/r-ch03/b/b4?e=e-20270102-101530-ch03-q7m2","nominated_at":"2027-01-02T11:40:03+09:00","nominated_by":"ipad-3fa1c2d0"}"#
        var q = p; q.origin = try PatternJSON.decode(Origin.self, Data(sheet.utf8))
        XCTAssertEqual(q.problems(), [])

        let skeleton = #"{"format":"rs-skeleton/1","blocks":[{"k":"callout","label":"ツボ","smd":"〈着眼点〉"},{"k":"cases","items":[{"label":"(1)","cond_smd":"〈条件〉","smd":"〈説明〉","fig":"〈状態を示す図〉","result_smd":"〈結果〉"}],"repeat":"items"}]}"#
        let s = try RSJSON.decode(Skeleton.self, Data(skeleton.utf8))
        XCTAssertEqual(s.blocks[1].repeats, "items"); XCTAssertEqual(s.problems(), [])
        XCTAssertEqual(try RSJSON.decode(Skeleton.self, RSJSON.encode(s)), s)

        let log = #"{"at":"2027-01-02T11:40:03+09:00","pattern_id":"pt-20261229-a1b2","rev":3,"sheet_id":"6b0e","rid":"r-ch03","eid":"e-1","sid":"s2","mode":"auto","outcome":"adopted","akapen_case":null}"#
        var usage = Usage()
        let issues = usage.add(Data((log + "\n" + log + "\n{\"at\":").utf8)), rows = usage.applications
        XCTAssertEqual(rows.count, 2); XCTAssertEqual(rows[0].outcome, .adopted); XCTAssertEqual(issues.map(\.code), ["application.line"])
    }

    func testProblemsAreFound() throws {
        let base = try XCTUnwrap(PatternCollection.initialInventory().0.entries.first).pattern
        func codes(_ f: (inout Pattern) -> Void) -> [String] { var p = base; f(&p); return p.problems().map(\.code) }
        XCTAssertEqual(codes { _ in }, [])
        XCTAssertEqual(codes { $0.id = "pt-1" }, ["pattern.id"])
        XCTAssertEqual(codes { $0.elements = ["E13"] }, ["pattern.elements"])
        XCTAssertEqual(codes { $0.when.lapKinds = ["first"] }, ["pattern.lap_kinds"])
        XCTAssertEqual(codes { $0.rev = 2 }, ["pattern.changelog"])
        func handout(_ p: inout Pattern, _ f: (inout Origin.Handout) -> Void) { if case .handout(var h) = p.origin { f(&h); p.origin = .handout(h) } }
        XCTAssertEqual(codes { handout(&$0) { $0.docSha256 = nil } }, ["origin.handout"], "登録には、出所の矩形とハッシュが要る")
        let bare: (inout Origin.Handout) -> Void = { $0.bbox = nil; $0.docSha256 = nil; $0.uri = Origin.handoutURI(doc: $0.doc, page: $0.page, bbox: nil) }
        XCTAssertEqual(codes { handout(&$0, bare) }, ["origin.handout"])
        XCTAssertEqual(codes { $0.status = .candidate; handout(&$0, bare) }, [], "候補のうちは無くてよい")
        XCTAssertEqual(codes { handout(&$0) { $0.page = 2 } }, ["origin.uri"])
        XCTAssertEqual(codes { handout(&$0) { $0.bbox = Rect(0, 0, 1, 1) } }, ["origin.uri"])
        XCTAssertEqual(codes { handout(&$0) { $0.more?[0].bbox.w = 0 } }, ["origin.uri", "origin.bbox"], "ほかの箇所も同じように確かめる")
        XCTAssertEqual(codes { $0.supersededBy = "pt-20261229-0c02" }, ["pattern.superseded_by"])
    }

    // MARK: 読み込み

    private func write(_ entries: [(PatternCollection.Entry, revisions: [PatternCollection.Entry])]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rkbible-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        for (e, revs) in entries {
            let d = dir.appendingPathComponent(e.pattern.id)
            try FileManager.default.createDirectory(at: d.appendingPathComponent("revisions"), withIntermediateDirectories: true)
            try PatternJSON.encode(e.pattern).write(to: d.appendingPathComponent("pattern.json"))
            try RSJSON.encode(e.skeleton).write(to: d.appendingPathComponent("skeleton.json"))
            for r in revs { try Revision(r).encoded().write(to: d.appendingPathComponent("revisions/\(r.pattern.rev).json")) }
        }
        return dir
    }

    func testLoadKeepsGoodOnesAndReportsBadOnes() throws {
        let n1 = try nominate(sample, meta("pt-20270102-aaaa")).entry
        var n2 = n1
        n2.pattern.rev = 2; n2.pattern.name = "直した型"
        n2.pattern.changelog.append(.init(rev: 2, at: "2027-01-03T09:40:00+09:00", by: "user", reason: "名前を変えた"))
        var other = try nominate(sample, meta("pt-20270102-bbbb")).entry
        other.pattern.parents = ["pt-20270102-zzzz"]
        var broken = other; broken.pattern.id = "pt-20270102-cccc"; broken.pattern.elements = ["E99"]
        let dir = try write([(n2, [n1, n2]), (other, []), (broken, [])])
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("pt-20270102-dddd"), withIntermediateDirectories: true)

        let (c, issues) = try PatternCollection.load(dir)
        XCTAssertEqual(c.activeRevs, ["pt-20270102-aaaa": 2, "pt-20270102-bbbb": 1])
        XCTAssertEqual(issues.map(\.code), ["revision", "pattern.elements", "pattern.read", "pattern.link", "pattern.link"], "親の型も無い")
        // 古い版は、当時の内容で返る
        XCTAssertEqual(c.entry(PatternRef(id: "pt-20270102-aaaa", rev: 1))?.pattern.name, n1.pattern.name)
        XCTAssertEqual(c.entry(PatternRef(id: "pt-20270102-aaaa", rev: 2))?.pattern.name, "直した型")
        XCTAssertNil(c.entry(PatternRef(id: "pt-20270102-aaaa", rev: 3)))
        XCTAssertEqual(try PatternCollection.load(dir).0.entries, c.entries)
    }

    // MARK: 昇格

    private let sample = Selection(doc: PrintDoc(eid: "e-1", rid: "r-ch03", chapterID: "ch03", sections: [
        Section(sid: "s1", pattern: PatternRef(id: "pt-20261229-a1b2", rev: 3), blocks: [
            Block(Meta("b1"), .h(Head(num: "①", style: .circled, text: "なぜ、圧力で考えるのか？"))),
            Block(Meta("b2", src: ["kocr://b0042/b/1-0"]), .callout(label: "ツボ", smd: "[[box:空間]]に注目{{v:ですよ}}", leaderTo: "b4")),
            Block(Meta("b3"), .cases([CaseItem(Meta("b4", lineage: ["pick:1"]), label: "(1)", cond: "残らない", smd: "不飽和", fig: "obj:1", result: "$p<p_v$"),
                                      CaseItem(Meta("b5"), label: "(2)", cond: "残る", smd: "飽和")])),
        ]), Section(sid: "s2", blocks: [Block(Meta("b6"), .p(smd: "続き"))])]), bids: ["b2", "b5"], sids: ["0b6c"], oids: [], bbox: Rect(28, 640, 539, 420))
    private func meta(_ id: String) -> NominationMeta {
        NominationMeta(patternID: id, bookID: "b0042", bookTitle: "化学", chapterTitle: "蒸気圧", sheetID: "6b0e", lap: 2, lapKind: "deepen",
                       bookTypes: ["受験"], at: "2027-01-02T11:40:03+09:00", device: "ipad-3fa1c2d0", goodPoint: "図が右にあって見比べやすい")
    }

    func testNominate() throws {
        let n = try nominate(sample, meta("pt-20270102-aaaa")), p = n.entry.pattern
        XCTAssertEqual(p.problems() + n.entry.skeleton.problems(), [])
        XCTAssertEqual(p.name, "蒸気圧の注記・場合分け"); XCTAssertEqual(p.level, .section); XCTAssertEqual(p.tidy, .pending)
        XCTAssertEqual(p.parents, ["pt-20261229-a1b2"]); XCTAssertEqual(p.elements, ["E2", "E3", "E4", "E7", "E8"])
        XCTAssertEqual(p.when.lapKinds, ["deepen"]); XCTAssertTrue(p.changelog[0].reason.contains("見比べやすい"))
        guard case .sheet(let s) = p.origin else { return XCTFail() }
        XCTAssertEqual(s.bids, ["b2", "b3"], "一部だけ囲んだ場合分けは、全体を対象にする"); XCTAssertEqual(s.focus, ["b5"])
        XCTAssertEqual(s.uri, "rs://sheet/6b0e/r/r-ch03/b/b2?e=e-1")
        let want = #"{"blocks":[{"k":"callout","label":"ツボ","leader_to":"b4","smd":"〈着眼点〉"},{"items":[{"bid":"b4","cond_smd":"〈条件〉","fig":"〈状態を示す図〉","label":"(1)","result_smd":"〈結果〉","smd":"〈説明〉"}],"k":"cases","repeat":"items"}],"format":"rs-skeleton/1"}"#
        XCTAssertEqual(String(decoding: try RSJSON.encode(n.entry.skeleton), as: UTF8.self), want)
        XCTAssertEqual(String(decoding: try PatternJSON.encode(n.op, pretty: false), as: UTF8.self),
                       #"{"bbox":[28,640,539,420],"bids":["b2","b3"],"eid":"e-1","oids":[],"op":"pat.nominate","pattern_id":"pt-20270102-aaaa","rev":1,"rid":"r-ch03","sids":["0b6c"]}"#)
        XCTAssertEqual(try nominate(sample, meta("pt-20270102-aaaa")), n)
        var none = sample; none.bids = ["b99"]
        XCTAssertThrowsError(try nominate(none, meta("pt-20270102-aaaa")))
    }
}
