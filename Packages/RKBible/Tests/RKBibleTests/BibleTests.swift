import Foundation
import RKTypeset
import RSLLM
import RSLLMTestSupport
import Testing
import enum RSFormat.JSONValue
import enum RSFormat.OpBody
import struct RSFormat.PatternNomination
import enum RSFormat.Schema
@testable import RKBible
import struct RKBible.Pattern  // macOS の MacTypes.h にも同じ名前がある

private let selection = Selection(doc: sampleDoc(), bids: ["b2", "b5"], oids: ["0b6c1a52-1111-4222-8333-444455556666"], bbox: Rect(28, 100, 539, 400))
private func meta(_ id: String, name: String? = nil) -> NominationMeta {
    NominationMeta(
        patternID: id, bookID: "b0042", bookTitle: "本", chapterTitle: "第3章", sheetID: "6b0e1a52-1111-4222-8333-444455556666", lap: 2, lapKind: "deepen", bookTypes: ["理科"], at: "2027-01-02T11:40:03+09:00",
        device: ipad, name: name, goodPoint: "図が大きい")
}
private func path(_ id: String, _ file: String) -> String { "_system/bible/patterns/\(id)/\(file)" }

@Suite("型コレクションの操作")
struct BibleTests {
    @Test func 初めての置き方() async throws {
        let files = MemoryFiles(), bible = try await makeBible(files, registered: false)
        #expect(await bible.issues.isEmpty)
        #expect(await bible.collection.entries.count == 20)
        #expect(await files.text("_system/skills/kumihan/SKILL.md")?.components(separatedBy: "\n## ").count == 9)  // 8 節
        #expect(await bible.skills.marks.marks.count == 7)
        // もう一度置いても、直したものは戻さない
        try await bible.revise(c06, [.name("直した名前")], reason: "分かりやすく")
        await files.set("_system/skills/akapen/SKILL.md", Data("# 手で直した\n".utf8))
        let again = try await makeBible(files, registered: false)
        #expect(await again.collection.entry(c06)?.pattern.name == "直した名前")
        #expect(await again.skills.akapen.text == "# 手で直した\n")
    }

    /// ユーザーが登録するまでは型ではない（§7.3）。初期在庫は候補として書き、清書には渡さない。
    @Test func 初期在庫は候補で書く() async throws {
        let files = MemoryFiles(), bible = try await makeBible(files, registered: false)
        let inventory = try PatternCollection.initialInventory().0.entries
        #expect(inventory.count == 20)
        for stock in inventory {
            let id = stock.pattern.id, data = try #require(await files.read(path(id, "pattern.json")))
            #expect(Schema.validate(data, kind: .pattern).map(\.description) == [], "\(id)")
            // 状態と、登録の日時・端末のほかは、組み込みのまま
            var wanted = stock.pattern
            guard case .handout(var h) = wanted.origin else { Testing.Issue.record("\(id) の出所が塾プリントではない"); continue }
            h.registeredAt = nil; h.registeredBy = nil
            wanted.origin = .handout(h); wanted.status = .candidate
            #expect(try PatternJSON.decode(Pattern.self, data) == wanted, "\(id)")
            #expect(try Revision(#require(await files.read(path(id, "revisions/1.json")))).entry == .init(pattern: wanted, skeleton: stock.skeleton), "\(id)")
        }
        #expect(await bible.collection.activeRevs.isEmpty)
        for kind in ["pass", "deepen", "reharvest"] {
            #expect(try await bible.catalog(.init(scope: .region, bookTypes: [], lapKind: kind)).patterns.isEmpty, "\(kind)")
        }
        let index = try #require(await files.text("_system/bible/INDEX.md"))
        #expect(index.contains("## 登録前の候補") && !index.contains("## 使う型"))
    }

    /// もう登録した型は、もう一度置いても候補に戻らない。
    @Test func 登録した型は候補に戻さない() async throws {
        let all = MemoryFiles()
        try await registerInventory(all)
        // C20 だけは、まだ置いていない
        let files = MemoryFiles(await all.contents.filter { !$0.key.contains("pt-20261229-0c20") })
        let bible = try await makeBible(files, registered: false)
        #expect(await bible.issues.isEmpty)
        #expect(await bible.collection.activeRevs.count == 19)
        #expect(await bible.collection.entries.filter { $0.pattern.status == .candidate }.map(\.pattern.id) == ["pt-20261229-0c20"])
    }

    @Test func 直して引退させる() async throws {
        let files = MemoryFiles(), bible = try await makeBible(files)
        let first = await files.contents[path(c06, "revisions/1.json")]
        let p = try await bible.revise(c06, [.lapKinds(["pass"]), .signals(["条件で分かれる"])], reason: "通しでも使う")
        #expect(p.rev == 2 && p.changelog.map(\.rev) == [1, 2] && p.changelog[1].by == "user" && p.changelog[1].at.hasPrefix("2027-01-02T11:00:"))
        #expect(await files.contents[path(c06, "revisions/1.json")] == first)
        #expect(Schema.validate(try #require(await files.read(path(c06, "pattern.json"))), kind: .pattern).map(\.description) == [])
        // 同じ値なら版を上げない。形の正しくない変更は書かない
        #expect(try await bible.revise(c06, [.lapKinds(["pass"])], reason: "同じ").rev == 2)
        await #expect(throws: BibleError.self) { try await bible.revise(c06, [.lapKinds(["first"])], reason: "だめ") }
        #expect(await files.list("_system/bible/patterns/\(c06)/revisions") == ["1.json", "2.json"])

        await #expect(throws: BibleError.unknownPattern("pt-x")) { try await bible.retire(c06, reason: "", supersededBy: "pt-x") }
        try await bible.retire(c06, reason: "C09 で足りる", supersededBy: "pt-20261229-0c09")
        #expect(await bible.collection.activeRevs[c06] == nil)
        #expect(await bible.collection.entry(PatternRef(id: c06, rev: 1)) != nil)  // 使った版からは引ける
        #expect(await files.text("_system/bible/CHANGELOG.md")?.contains("rev 3: C09 で足りる（user）") == true)
    }

    /// 別の端末が同じ型を直していたら、変更を重ねる。同じ項目がぶつかったときだけ知らせる（§15.3.4）。
    @Test func ほかの端末とぶつかる() async throws {
        let files = MemoryFiles(), a = try await makeBible(files), b = try await makeBible(files, device: "mac-1", install: false)
        try await b.revise(c06, [.name("Mac で付けた名前")], reason: "名前")
        let p = try await a.revise(c06, [.description("iPad で直した説明")], reason: "説明", base: 1)
        #expect(p.rev == 3 && p.name == "Mac で付けた名前" && p.description == "iPad で直した説明")
        await #expect(throws: BibleError.conflict(id: c06, fields: ["name"])) { try await a.revise(c06, [.name("iPad で付けた名前")], reason: "名前", base: 1) }
        // 同じ値にする変更なら、ぶつかったことにしない
        #expect(try await a.revise(c06, [.name("Mac で付けた名前")], reason: "名前", base: 1).rev == 3)
    }

    /// 書く瞬間に割り込まれても、相手の変更も自分の変更も失わない。骨格だけの変更でも同じ。
    @Test func 書く途中で割り込まれる() async throws {
        let base = MemoryFiles()
        _ = try await makeBible(base)
        let bump: @Sendable (Data) throws -> Data = { d in
            var p = try PatternJSON.decode(Pattern.self, d)
            p.stats.offered += 1
            return try PatternJSON.encode(p)
        }
        let bible = try await makeBible(Interrupting(base, [(path(c06, "pattern.json"), bump)]), install: false)
        let shorter = Skeleton([await bible.collection.entry(c06)!.skeleton.blocks[0]])
        let p = try await bible.revise(c06, [.skeleton(shorter)], reason: "短く")
        #expect(p.stats.offered == 1)
        let again = try await makeBible(base, install: false)
        #expect(await again.collection.entry(c06)?.skeleton == shorter)
        #expect(await again.collection.entry(c06)?.pattern == p)
        #expect(await again.issues.isEmpty)
    }

    @Test func 手で直したファイルを取り込む() async throws {
        let files = MemoryFiles(), bible = try await makeBible(files)
        #expect(try await bible.adoptManualEdits().isEmpty)
        var p = await bible.collection.entry(c06)!.pattern
        p.name = "Windows で直した名前"
        await files.set(path(c06, "pattern.json"), try PatternJSON.encode(p))
        await files.set(path("pt-20261229-0c02", "pattern.json"), Data("{壊れた".utf8))
        #expect(try await bible.adoptManualEdits() == [c06])
        #expect(await bible.collection.entry(c06)?.pattern.rev == 2)
        #expect(await bible.collection.entry(c06)?.pattern.changelog.last?.reason == "ファイルを直接編集")
        #expect(await bible.issues.map(\.code) == ["pattern.read"])
        #expect(await bible.collection.entry("pt-20261229-0c02") == nil)
        #expect(try await bible.adoptManualEdits().isEmpty)
    }

    // MARK: 指名と整え

    private func tidyReply(_ e: PatternCollection.Entry, smd: @escaping (WireBlock) -> String = { $0.smd.isEmpty ? "" : "〈場面の\($0.bid)〉" }) throws -> MockTransport.Reply {
        var w = e.skeleton.wire
        for i in w.blocks.indices { w.blocks[i].smd = smd(w.blocks[i]) }
        let v: JSONValue = [
            "name": "場合分けと大きな図", "level": "section", "description": "場合分けの後に大きな図を置く", "elements": ["E2"], "skeleton": try json(w.blocks),
            "when": ["book_types": [], "lap_kinds": ["pass"], "signals": ["条件で結論が分かれる"]], "good_points": "図が見やすい",
        ]
        return .message(.text(try v.text))
    }

    @Test func オフラインで指名して後で整える() async throws {
        let files = MemoryFiles(), bible = try await makeBible(files), id = "pt-20270102-aaaa"
        let n = try await bible.nominate(selection, meta(id), example: Data("png".utf8))
        #expect(n.tidyPending && n.pattern.name == "第3章の場合分け・図" && n.pattern.parents == [c06])
        #expect(n.op == .patNominate(PatternNomination(
            patternID: id, rev: 1, rid: "r-ch03", eid: "e-1", bids: ["b2", "b5"], oids: [UUID(uuidString: "0B6C1A52-1111-4222-8333-444455556666")!], bbox: [28, 100, 539, 400])))
        #expect(await files.list("_system/bible/patterns/\(id)") == ["example.png", "pattern.json", "revisions", "skeleton.json"])
        #expect(await bible.untidy == [id])

        let t = MockTransport([try tidyReply(await bible.collection.entry(id)!)])
        let p = try await bible.tidy(id, client: .mock(t), options: LLMCallOptions())
        #expect(p.rev == 2 && p.tidy == .done && p.name == "場合分けと大きな図" && p.when.signals == ["条件で結論が分かれる"])
        #expect(p.when.lapKinds == ["deepen"] && p.when.bookTypes == ["理科"])  // シートで決まっている条件は変えない
        #expect(p.elements.contains("E2") && p.elements.contains("E4") && p.changelog[1].reason == "名前と説明を整えた: 図が見やすい")
        let e = try #require(await bible.collection.entry(id))
        #expect(e.skeleton.outline == "cases〈場面の\(e.skeleton.wire.blocks[1].bid)〉＋図（繰り返し） → fig〈場面の\(e.skeleton.wire.blocks.last!.bid)〉")
        #expect(await bible.untidy.isEmpty)
        #expect(try await bible.tidy(id, client: .mock(MockTransport()), options: LLMCallOptions()).rev == 2)  // 済んでいれば送らない
        #expect(try await makeBible(files, install: false).issues.isEmpty)
    }

    @Test func 名前を付けて指名する() async throws {
        let bible = try await makeBible(MemoryFiles())
        let entry = try RKBible.nominate(selection, meta("pt-20270102-bbbb")).entry
        // 先に頼んだ案が間に合えば、整えまで済んだ形で保存する
        let t = MockTransport([try tidyReply(entry)])
        let s = try await bible.suggest(selection, meta("pt-20270102-bbbb"), TidyMaterial(image: Data("png".utf8), blocks: sampleDoc().sections[0].blocks), client: .mock(t), options: LLMCallOptions())
        #expect(t.body(0)["messages"]?.arrayValue?[0]["content"]?.arrayValue?.map { $0["type"] } == ["image", "text"])
        let n = try await bible.nominate(selection, meta("pt-20270102-bbbb", name: "自分の名前"), suggestion: s)
        #expect(!n.tidyPending && n.pattern.name == "自分の名前" && n.pattern.description == "場合分けの後に大きな図を置く" && n.pattern.example == nil)

        // 後で整えるときも、ユーザーの付けた名前は残す
        _ = try await bible.nominate(selection, meta("pt-20270102-cccc", name: "もう一つ"))
        let p = try await bible.tidy("pt-20270102-cccc", client: .mock(MockTransport([try tidyReply(entry)])), options: LLMCallOptions())
        #expect(p.name == "もう一つ" && p.tidy == .done)
    }

    /// LLM は、骨格の役割の名前だけを直せる。形を変えた出力は通さない。
    @Test func 骨格の形は変えさせない() async throws {
        let bible = try await makeBible(MemoryFiles()), id = "pt-20270102-aaaa"
        _ = try await bible.nominate(selection, meta(id))
        let e = await bible.collection.entry(id)!
        let content = try tidyReply(e) { $0.smd.isEmpty ? "" : "沸点は 100℃" }
        await #expect(throws: JobFailure.self) { try await bible.tidy(id, client: .mock(MockTransport([content, content])), options: LLMCallOptions()) }
        #expect(await bible.untidy == [id])  // 整えられなくても、型はそのまま使える
    }

    @Test func 指名を取り消す() async throws {
        let files = MemoryFiles(), bible = try await makeBible(files), id = "pt-20270102-aaaa"
        _ = try await bible.nominate(selection, meta(id))
        try await bible.setNomination(id, isLive: false)
        #expect(await bible.collection.entry(id)?.pattern.status == .withdrawn)
        #expect(await bible.collection.activeRevs[id] == nil)
        #expect(try await makeBible(files, install: false).collection.entry(id)?.pattern.status == .withdrawn)  // ファイルは残る
        #expect(try await bible.adoptManualEdits().isEmpty)
        try await bible.setNomination(id, isLive: true)
        #expect(await bible.collection.activeRevs[id] == 1)
        try await bible.setNomination(c06, isLive: false)  // 塾プリントの型には効かない
        #expect(await bible.collection.activeRevs[c06] == 1)
    }

    @Test func 版の無い部分を指名する() async throws {
        let bible = try await makeBible(MemoryFiles())
        let draft = DraftSelection(rid: "r-ch01", items: [.picks(["p1", "p2"]), .card("q1"), .ink(sids: ["s1"], size: Size(200, 20)), .ink(sids: ["s2"], size: Size(200, 150))], bbox: Rect(0, 0, 500, 400))
        let n = try await bible.nominate(draft, meta("pt-20270102-dddd"))
        #expect(await bible.collection.entry("pt-20270102-dddd")?.skeleton.outline == "list〈拾った語や文〉（繰り返し） → keep → space → figslot〈描く図〉")
        guard case .patNominate(let op) = n.op else { Testing.Issue.record("op が違う"); return }
        #expect(op.eid == nil && op.bids.isEmpty && n.pattern.name == "第3章の箇条・残したカード・余白")
    }

    /// 平坦な形にして戻しても、骨格は変わらない。
    @Test func 骨格の往復() throws {
        var all = try PatternCollection.initialInventory().0.entries.map(\.skeleton)
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../RKTypeset/Tests/RKTypesetTests/Fixtures/all20.print.json").standardized
        let doc = try RSJSON.decode(PrintDoc.self, Data(contentsOf: fixture))
        all.append(Skeleton(from: doc.sections.flatMap(\.blocks)))
        #expect(Set(all.last!.blocks.map(\.block.k)).count >= 18)
        for s in all { #expect(try Skeleton(s.wire) == s) }
    }

    // MARK: 一覧と統計

    @Test func 条件に合う型を並べる() async throws {
        let bible = try await makeBible(MemoryFiles()), mine = "pt-20270102-aaaa"
        _ = try await bible.nominate(selection, meta(mine))
        func ids(_ c: CatalogContext) async throws -> [String] { try await bible.catalog(c).patterns.map(\.id) }
        let deepen = try await ids(.init(scope: .region, bookTypes: ["理科"], lapKind: "deepen"))
        #expect(deepen.contains(mine) && deepen.contains(c06))
        #expect(!(try await ids(.init(scope: .region, bookTypes: ["歴史"], lapKind: "deepen")).contains(mine)))
        #expect(!(try await ids(.init(scope: .region, bookTypes: ["理科"], lapKind: "pass")).contains(mine)))
        let regions = Set(await bible.collection.entries.filter { $0.pattern.level == .region }.map(\.pattern.id))
        #expect(!regions.isEmpty)
        #expect(Set(try await ids(.init(scope: .section, bookTypes: [], lapKind: "reharvest"))).isDisjoint(with: regions))

        // ピン → 採用率 → 最近使った順
        let refs = deepen.map { PatternRef(id: $0, rev: 1) }
        func typeset(_ eid: String, _ used: String, _ adopted: Bool) async throws {
            try await bible.record(TypesetResult(sheetID: "s", rid: "r", eid: eid, lap: 2, lapKind: "deepen", offered: refs, uses: [.init(sid: "s1", pattern: PatternRef(id: used, rev: 1), isAdopted: adopted)]))
        }
        try await typeset("e-1", c06, true)
        try await typeset("e-2", mine, false)
        let c = try await bible.catalog(.init(scope: .region, bookTypes: ["理科"], lapKind: "deepen", pinned: ["pt-20261229-0c20"]))
        #expect(c.patterns.prefix(3).map(\.id) == ["pt-20261229-0c20", c06, mine])
        let line = try JSONValue(parsing: String(c.text.split(separator: "\n")[1]))
        #expect(line["id"] == .string(c06) && line["skeleton"]?.stringValue?.contains("cases") == true && c.text.split(separator: "\n").count == c.patterns.count)
        #expect(!c.needsNarrowing && c.roughTokens / c.patterns.count < 300)
    }

    @Test func 適用の記録と統計() async throws {
        let files = MemoryFiles(), a = try await makeBible(files), b = try await makeBible(files, device: "mac-1", install: false)
        let ref = PatternRef(id: c06, rev: 1)
        try await a.record(TypesetResult(sampleDoc(eid: "e-1"), sheetID: "s", lap: 2, lapKind: "deepen", offered: [ref, PatternRef(id: "pt-20261229-0c02", rev: 1)]))
        try await b.load()
        try await b.record(TypesetResult(sampleDoc(eid: "e-2"), sheetID: "s", lap: 2, lapKind: "deepen", offered: [ref], adopted: []))
        #expect(await files.list("_system/bible/applications") == ["\(ipad).jsonl", "mac-1.jsonl"])
        let line = try JSONValue(parsing: String(try #require(await files.text("_system/bible/applications/\(ipad).jsonl")).split(separator: "\n")[1]))
        #expect(line["pattern_id"] == .string(c06) && line["sheet_id"] == "s" && line["mode"] == "auto" && line["outcome"] == "adopted" && line["sid"] == "s1")
        let s = try #require(try await makeBible(files, install: false).collection.entry(c06)?.pattern.stats)
        #expect(s.offered == 2 && s.used == 2 && s.adopted == 1 && s.lastUsedAt != nil)
        #expect(await b.usage.stats("pt-20261229-0c02").offered == 1)
        let m = await b.metrics()
        #expect(m.typesets == 2 && m.retypesets == ["s/r-ch03": 1] && m.adoption[c06] == 0.5 && m.marksPerTypeset == 0)
        #expect(await b.collection.entry(c06)?.pattern.rev == 1)  // 統計では版を上げない
    }

    /// 周回の種類ごとの採用率から、適用条件の見直しを提案する（§7.9）。
    @Test func 条件の見直し() async throws {
        let files = MemoryFiles(), bible = try await makeBible(files)
        try await bible.revise(c06, [.lapKinds(["deepen", "reharvest"])], reason: "そろえる", base: nil)
        let rev = await bible.collection.entry(c06)!.pattern.rev, ref = PatternRef(id: c06, rev: rev)
        var n = 0
        func typeset(_ kind: String, _ outcomes: [Bool?], _ ref: PatternRef, _ mode: Application.Mode = .auto) async throws {
            for o in outcomes {
                n += 1
                try await bible.record(TypesetResult(
                    sheetID: "s", rid: "r", eid: "e-\(n)", lap: 2, lapKind: kind, mode: mode, offered: [ref], uses: o.map { [.init(sid: "s1", pattern: ref, isAdopted: $0)] } ?? []))
            }
        }
        try await typeset("deepen", [nil, nil, false, true], ref)
        #expect(try await bible.review().isEmpty)  // まだ 4 回
        try await typeset("deepen", [nil], ref)
        try await typeset("reharvest", [true, true, nil, true, true], ref)
        let first = try await bible.review()
        #expect(first.map(\.change) == [.init(.lapKinds, texts: ["reharvest"])] && first[0].source == .adoption && first[0].reason.contains("5 回渡して 1 回"))
        #expect(try await bible.review().isEmpty)  // 同じ提案を重ねない

        // 却下したら、記録がまた溜まるまで言わない
        try await bible.reject(first[0].id)
        #expect(try await bible.review().isEmpty)
        try await typeset("deepen", [nil, nil, nil, nil, nil], ref)
        let second = try await bible.review()
        #expect(second.count == 1)
        try await bible.approve(second[0].id)
        let p = await bible.collection.entry(c06)!.pattern
        #expect(p.when.lapKinds == ["reharvest"] && p.rev == rev + 1 && p.changelog.last?.proposal == second[0].id)
        #expect(try await bible.review().isEmpty)  // 条件を変える前の記録では判断しない

        // 条件に無い周回で当てて、よく採用された
        let now = PatternRef(id: c06, rev: p.rev)
        try await typeset("pass", [true, true], now, .explicit)
        #expect(try await bible.review().map(\.change) == [.init(.lapKinds, texts: ["reharvest", "pass"])])
        // 1 つしか無い周回を外すと「制限なし」になってしまうので、一時停止にする
        try await typeset("reharvest", [nil, nil, nil, nil, nil], now)
        let pause = try await bible.review()
        #expect(pause.map(\.change) == [.init(.status, texts: ["paused"])])
        try await bible.approve(pause[0].id)
        #expect(await bible.collection.entry(c06)?.pattern.status == .paused)
        #expect(try await makeBible(files, install: false).issues.isEmpty)
    }

    /// 提案の後で骨格が変わっていたら、差分は当てない。
    @Test func 古い提案() async throws {
        let bible = try await makeBible(MemoryFiles())
        let e = await bible.collection.entry(c06)!, bid = e.skeleton.wire.blocks[0].bid
        let p = Proposal(
            format: Proposal.formatID, id: "pp-20270102-0001", at: "2027-01-02T11:00:00+09:00", source: .akapen, target: .pattern, targetId: c06, baseRev: 1,
            change: .init(.skeleton, patch: [AkapenOp(.delete, bid: bid)]), reason: "減らす", evidence: ["cs-1", "cs-2"], status: .open)
        try await bible.write(p, expected: nil)
        try await bible.revise(c06, [.name("名前だけ")], reason: "名前")
        try await bible.revise(c06, [.skeleton(Skeleton(Array(e.skeleton.blocks.reversed())))], reason: "並べ替え")
        await #expect(throws: BibleError.stale(p.id)) { try await bible.approve(p.id) }
        #expect(await bible.openProposals.map(\.id) == [p.id])
    }

    @Test func スキルを手で直す() async throws {
        let files = MemoryFiles(), bible = try await makeBible(files), base = await bible.skills.kumihan.text
        try await bible.editSkill(.kumihan, text: base + "追記\n", base: base, reason: "言い回し")
        #expect(await files.text("_system/skills/kumihan/SKILL.md") == base + "追記\n")
        let log = try #require(await files.text("_system/bible/CHANGELOG.md"))
        #expect(log.contains("〔スキル kumihan〕pp-") && log.contains(": 言い回し（user）\n"))
        await #expect(throws: SystemFileError.self) { try await bible.editSkill(.kumihan, text: "x", base: base, reason: "古い画面から") }
        // 節が無い文書にも規則を足せる。同じ規則は重ねない
        let doc = SkillDocument(name: .akapen, text: "# 短い\n").adding(rule: "一つ\n目", day: "2027-01-02", cases: ["cs-1"])
        #expect(doc.text == "# 短い\n\n## 学んだ規則\n\n- 2027-01-02 一つ 目（cs-1）\n")
        #expect(doc.adding(rule: "一つ\n目", day: "2027-01-02", cases: ["cs-1"]) == doc)
        #expect(SkillDocument(name: .akapen, text: "## 学んだ規則\n- a\n\n## 後\n").adding(rule: "b", day: "d", cases: []).text == "## 学んだ規則\n- a\n- d b\n\n## 後\n")
        // Windows の改行を保つ。小さい見出しと、コードの囲みの中は、節の終わりにしない
        let windows = "# 組版\r\n\r\n### 学んだ規則\r\n\r\n- a\r\n\r\n```\r\n# 例\r\n```\r\n\r\n#### 細目\r\n\r\n- b\r\n\r\n## 後\r\n"
        #expect(SkillDocument(name: .kumihan, text: windows).adding(rule: "c", day: "d", cases: []).text == windows.replacingOccurrences(of: "- b\r\n", with: "- b\r\n- d c\r\n"))
    }

    /// notectl も同じ一覧を作り直す。スキルを直した理由と、いま読めない型の行は、ほかに記録が無いので消さない。
    @Test func 変更履歴を作り直す() async throws {
        let files = MemoryFiles(), bible = try await makeBible(files), at = "_system/bible/CHANGELOG.md"
        let broken = "pt-20261229-0c02"
        let byNotectl = "- 2027-01-02T03:00:00Z 〔スキル kumihan〕0123456789ab: 図は大きく（user）"
        await files.set(at, Data((try #require(await files.text(at)) + byNotectl + "\n覚え書き\n").utf8))
        await files.set(path(broken, "pattern.json"), Data("{".utf8))
        try await bible.load()
        try await bible.revise(c06, [.name("場合分け|右図")], reason: "名前")
        let log = try #require(await files.text(at)), lines = log.split(separator: "\n").filter { $0.hasPrefix("- ") }
        // 時差の書き方が違っても時刻の順（03:00Z は 12:00+09:00）
        #expect(lines.first.map(String.init) == byNotectl)
        #expect(lines[1].hasSuffix("〔型 \(c06)「場合分け\\|右図」〕rev 2: 名前（user）"))
        #expect(lines.count == 20 + 2 && lines.contains { $0.contains("〔型 \(broken)「") } && !log.contains("覚え書き"))
        #expect(await files.text("_system/bible/INDEX.md")?.contains("## 読めない型\n\n- 型 \(broken) を読めない") == true)
        try await bible.writeIndex()
        #expect(await files.text(at) == log)
    }

    /// 途中で落ちて残った写しの番号は使わない。履歴は 1 つも飛ばない（飛ぶと、ほかの道具が型を受け付けない）。
    @Test func 使われなかった版() async throws {
        let files = MemoryFiles(), bible = try await makeBible(files)
        var e = await bible.collection.entry(c06)!
        e.pattern.rev = 2
        e.pattern.changelog.append(.init(rev: 2, at: "2027-01-02T11:00:00+09:00", by: "akapen", reason: "落ちた"))
        await files.set(path(c06, "revisions/2.json"), try Revision(e).encoded())
        let p = try await bible.revise(c06, [.name("次")], reason: "名前")
        #expect(p.rev == 3 && p.changelog.map(\.rev) == [1, 2, 3])
        #expect(p.changelog[1].reason == "使われなかった版（落ちた）" && p.changelog[1].by == "akapen" && p.changelog[2].reason == "名前")
    }

    /// 構造化出力の決まり: どの object も項目が全部必須で、知らない項目を許さない（§6.7）。
    @Test func スキーマの形() {
        func check(_ v: JSONValue, _ at: String) {
            if v["type"] == "object" {
                #expect(v["additionalProperties"] == false, "\(at)")
                #expect(v["required"]?.arrayValue?.compactMap(\.stringValue) == v["properties"]?.objectValue?.keys, "\(at)")
            }
            for m in v.objectValue?.members ?? [] { check(m.value, at + "/" + m.key) }
        }
        check(AkapenWire.schema, "akapen")
        check(TidySuggestion.schema, "nominate")
    }
}
