import Foundation
import RKBible
import RKTypeset
import RSCanvasCore
import RSFlow
import RSFormat
import RSObjectsCore
import RSSpeechCore
import Testing

@testable import RSAppCore

@Suite struct 章の本文 {
    private let text = ChapterText([
        .init(key: .init(seq: 1, idx: 1), type: "heading", text: "蒸気圧"), .init(key: .init(seq: 1, idx: 2), type: "figure", text: ""),
        .init(key: .init(seq: 2, idx: 1), type: "paragraph", text: "**沸点**は｜外圧《がいあつ》と等しくなる温度。𠮷野"),
    ])
    @Test func 位置とブロックを行き来できる() {
        #expect(text.string == "蒸気圧\n沸点は外圧と等しくなる温度。𠮷野" && text.pieces.count == 2 && text.pieces[0].isHeading)
        #expect(text.range(of: .init(seq: 2, idx: 1)) == 4..<21 && text.piece(at: 3)?.key.seq == 1 && text.piece(at: 4)?.key.seq == 2)
        let word = text.selection(7..<9)
        #expect(word?.text == "外圧" && word?.key == .init(seq: 2, idx: 1))
        // ブロックをまたいだ選択は、始まりのブロックの分だけ
        #expect(text.selection(1..<8)?.text == "気圧" && text.selection(3..<4) == nil && text.selection(5..<5) == nil)
        #expect(text.selection(20..<21)?.text == "野")  // 2 つで 1 字の文字の後ろ
    }
}

@Suite struct 問答のスレッド {
    @Test func 続きと_同じ対象への問いはまとまる() {
        var t = AskThreads(), n = 0
        let now = Date(timeIntervalSince1970: 1_800_000_000), a = AskCard.Target.region(rid: "a"), b = AskCard.Target.region(rid: "b")
        func make() -> String { n += 1; return "t\(n)" }
        #expect(t.next(a, following: nil, now: now, make: make) == ("t1", nil))
        t.answered(now: now + 20)
        #expect(t.next(a, following: nil, now: now + 100, make: make) == ("t1", nil))
        // 別の対象に移ったら、前のスレッドが区切れる
        #expect(t.next(b, following: nil, now: now + 110, make: make) == ("t2", "t1"))
        #expect(t.next(b, following: nil, now: now + 300, make: make) == ("t3", "t2"))
        #expect(t.next(a, following: "t1", now: now + 310, make: make) == ("t1", "t3"))
        t.answered(now: now + 320)
        #expect(t.idle(90, now: now + 400) == nil && t.idle(90, now: now + 410) == "t1" && t.idle(90, now: now + 900) == nil && t.close() == nil)
    }
}

@MainActor @Suite struct 型と運び方の材料 {
    private let root = FileManager.default.temporaryDirectory.appending(path: "rs-\(UUID().uuidString)")
    private func open() async throws -> (LocalSheetSession, SheetDocument) {
        let s = try await JournalStore(applicationSupport: root, vaultID: "v").openSheet(bookID: "b1", title: "本", chapters: [("ch01", "蒸気圧"), ("ch02", "沸騰")], device: device)
        let blocks = [("b1", "液体が蒸発できる圧力には限界がある。"), ("b2", "温度だけで決まる。")].map { Block(Meta($0.0), .p(smd: $0.1)) }
        let doc = PrintDoc(eid: "e-20270101-000000-ch01-aaaa", rid: "r-ch01", chapterID: "ch01", sections: [Section(sid: "s1", head: Head(num: "1", style: .boxed, text: "蒸気圧"), blocks: blocks)])
        let e = Edition(meta: EditionMeta(eid: doc.eid, rid: "r-ch01", sheetID: s.manifest.sheetID, createdAt: "2027-01-01T00:00:00+09:00", lap: 1, lapKind: "pass", parent: nil, reason: .typeset), print: try doc.json())
        _ = try await s.writeEdition(e)
        let d = SheetDocument(session: s)
        try d.adopt(e)
        return (s, d)
    }

    @Test func ふりかえりは_型なしで採用された節を並べる() async throws {
        let (s, d) = try await open(); defer { try? FileManager.default.removeItem(at: root) }
        let metas = await s.editions()
        let digest = LapDigest(lap: 1, editions: metas, document: d)
        #expect(digest.editions == 1 && digest.used.isEmpty && digest.unnamed.map(\.title) == ["蒸気圧　蒸気圧"])
        #expect(LapDigest(lap: 2, editions: metas, document: d).editions == 0)
        let part = try #require(d.blocks(ofSection: "s1", in: "r-ch01"))
        #expect(part.bids == ["b1", "b2"] && part.frame.height > 0 && d.blocks(ofSection: "s9", in: "r-ch01") == nil)
        // 型にした節は、もう勧めない
        s.append([try d.nominate(part, with: Selection(), name: nil, goodPoint: nil, device: device).op])
        #expect(LapDigest(lap: 1, editions: metas, document: d).unnamed.isEmpty)
    }

    @Test func 囲んだブロックを型にして_取り消せる() async throws {
        let (s, d) = try await open(); defer { try? FileManager.default.removeItem(at: root) }
        let region = try #require(d.region("r-ch01")?.scene), top = try #require(d.composed.scene.top(of: "r-ch01")), f = try #require(region.block("b2")?.frame)
        func ring(_ r: Rect2D) -> [Point2D] { [Point2D(r.x, r.y + top), Point2D(r.maxX, r.y + top), Point2D(r.maxX, r.maxY + top), Point2D(r.x, r.maxY + top)] }
        let circled = try #require(d.blocks(circledBy: ring(f.insetBy(-1))))
        #expect(circled.bids == ["b2"] && circled.rid == "r-ch01" && d.sections(of: circled) == ["s1"])
        // 半分しか入っていなければ、選ばない
        #expect(d.blocks(circledBy: ring(Rect2D(f.x, f.y, f.width / 2, f.height))) == nil)
        #expect(d.allBlocks(of: "r-ch01")?.bids.count == region.blocks.count && d.allBlocks(of: "r-ch02") == nil)

        let shelf = PatternShelf(system: root.appending(path: "_system"))
        let made = try d.nominate(circled, with: Selection(), name: "", goodPoint: "短い", device: device)
        try shelf.write(made.entry, example: Data([1]))
        s.append([made.op])
        let (entries, problems) = shelf.load()
        #expect(problems.isEmpty && entries.first?.pattern.name == "蒸気圧の段落" && entries.first?.pattern.status == .active)
        #expect(entries.count > 1 && entries.last?.pattern.status == .candidate)  // 初期在庫の候補も並ぶ
        #expect(PatternShelf.badge(try #require(entries.first).pattern) == "『本』1周目")
        #expect(throws: PatternShelf.Failure.notEditable) { try shelf.set(.paused, entries.last!) }

        let revised = try shelf.revise(entries[0], name: "短い段落", description: "一文で言い切る")
        #expect(revised.pattern.rev == 2 && shelf.load().problems.isEmpty && shelf.load().entries.first?.pattern.name == "短い段落")

        s.undo()
        try shelf.follow(s.state.nominations)
        #expect(shelf.load().entries.first { $0.pattern.id == made.entry.pattern.id }?.pattern.status == .withdrawn)
        s.redo()
        try shelf.follow(s.state.nominations)
        #expect(shelf.load().entries.first?.pattern.status == .active)
    }

    @Test func 初期在庫は_登録するまで候補のまま() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = PatternShelf(system: root.appending(path: "_system")), stock = try PatternCollection.initialInventory().0.entries
        let fresh = shelf.load()
        #expect(fresh.problems.isEmpty && fresh.entries.map(\.pattern.id) == stock.map(\.pattern.id))
        for e in fresh.entries {
            #expect(e.pattern.status == .candidate && e.pattern.problems().isEmpty)
            #expect(throws: PatternShelf.Failure.notEditable) { try shelf.set(.paused, e) }
            #expect(throws: PatternShelf.Failure.notEditable) { try shelf.revise(e, name: "別の名前", description: "") }
        }
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "_system").path))  // 読むだけでは、Vault に何も置かない

        // Vault に登録したものは、候補と二重に並ばず、状態も変えられる
        let c20 = try #require(stock.last)
        try shelf.write(c20)
        let (entries, problems) = shelf.load()
        #expect(problems.isEmpty && entries.count == stock.count && entries.first == c20 && entries.dropFirst().allSatisfy { $0.pattern.status == .candidate })
        try shelf.set(.paused, c20)
        #expect(shelf.load().entries.first { $0.pattern.id == c20.pattern.id }?.pattern.status == .paused)
    }

    @Test func 初期在庫の骨格を_全部絵にできる() throws {
        for e in try PatternCollection.initialInventory().0.entries {
            let made = SheetComposer().preview(e.skeleton)
            #expect(made.scene.height > 20 && made.scene.blocks.count >= e.skeleton.blocks.count && !made.planes.glyph.isEmpty, "\(e.pattern.name)")
            #expect(made.scene.blocks.allSatisfy { $0.frame.maxY <= made.scene.height }, "\(e.pattern.name)")
        }
    }

    @Test func 候補を登録すると使えるようになり_却下は戻せる() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let shelf = PatternShelf(system: root.appending(path: "_system")), all = shelf.load().entries
        let made = try shelf.register(all[0], lapKinds: ["deepen"], device: device)
        guard case .handout(let h) = made.pattern.origin else { return #expect(Bool(false)) }
        #expect(made.pattern.status == .active && made.pattern.when.lapKinds == ["deepen"] && h.registeredBy == device && h.registeredAt != nil)
        try shelf.reject(all[1])
        let after = shelf.load()
        #expect(after.problems.isEmpty && after.entries.count == all.count && after.entries.first == made)
        #expect(after.entries.last?.pattern.id == all[1].pattern.id && after.entries.last?.pattern.status == .rejected)
        #expect(throws: PatternShelf.Failure.notEditable) { try shelf.register(made, device: device) }
        #expect(try shelf.reject(after.entries.last!, false).pattern.status == .candidate)
        // 登録した型は、名前を変えても、清書の側が書いた使用統計を消さない。
        var used = made
        used.pattern.stats.used = 3
        try shelf.write(used)
        #expect(try shelf.revise(made, name: "別の名前", description: "").pattern.stats.used == 3)
    }

    @Test func 材料が増えたときだけ知らせる() async throws {
        let (s, d) = try await open(); defer { try? FileManager.default.removeItem(at: root) }
        func facts() -> FlowFacts { SheetFacts.make(s.state, .init(), today: "2027-01-01") }
        var watch = SheetWatch(s.state, facts())
        #expect(watch.update(s.state, facts()).isEmpty)
        d.pick(PickDraft(kind: .term, source: "kocr://b1/b/1-1", text: "蒸気圧", rid: "r-ch01"))
        let events = watch.update(s.state, facts())
        #expect(events.map(\.name) == ["region.material.changed"] && events[0].args["picks"] == 1 && events[0].args["rid"] == "r-ch01")
        s.undo()
        #expect(watch.update(s.state, facts()).isEmpty)
        for e in events + [SheetWatch.closed("t", facts()), FlowEvent("akapen.pending", ["rid": "r", "marks": 1])] {
            #expect(Set(try #require(FlowVocab.events.first { $0.name == e.name }).parameters.map(\.name)) == Set(e.args.members.map(\.key)))
        }
    }

    @Test func 足せるステップは_どれも検証を通る() throws {
        let pattern = try #require(FlowSeeds.standard(for: .lap))
        for (n, step) in (StepAdditions.choices.map { StepAdditions.step($0, sid: "u-0001") } + [StepAdditions.checklist("要点を 3 つ言う", sid: "u-0001")]).enumerated() {
            let issues = FlowValidate.check([.insert(after: "L3", step: step)], on: pattern).filter { $0.severity == .error }
            #expect(issues.isEmpty, "\(n): \(issues)")
            for a in step.actions { #expect(AppCommand(a.name, a.args) != nil || a.args.members.contains { $0.value.stringValue?.hasPrefix("$") == true }) }
        }
    }

    @Test func シートの中を探す() async throws {
        let (_, d) = try await open(); defer { try? FileManager.default.removeItem(at: root) }
        d.pick(PickDraft(kind: .term, source: "kocr://b1/b/1-1", text: "**ﾌｯﾄｳ**の条件", rid: "r-ch02"))
        #expect(SheetSearch.find("ふっとう", in: d).map(\.kind) == ["拾い"])
        #expect(SheetSearch.find("沸騰", in: d).map(\.rid) == ["r-ch02"])  // 章の名前
        let hits = SheetSearch.find("温度 決まる", in: d)
        #expect(hits.count == 1 && hits[0].kind == "本文" && hits[0].snippet.contains("温度だけで"))
        #expect(SheetSearch.find(" ", in: d).isEmpty && SheetSearch.find("無い語", in: d).isEmpty)
        #expect(SheetSearch.find("てがき", in: d, handwriting: [.init(rid: "r-ch01", frame: Rect2D(0, 0, 5, 5), text: "手書きテガキ")]).map(\.kind) == ["手書き"])
        let long = String(repeating: "あ", count: 40) + "沸点" + String(repeating: "い", count: 40)
        let shown = SheetSearch.snippet(long, SheetSearch.fold("沸点"))
        #expect(shown.count == 40 && shown.hasPrefix("…") && shown.hasSuffix("…"))  // 前後 18 字と「…」
    }

    @Test func カードの対象を_保存した形から戻す() async throws {
        let (s, d) = try await open(); defer { try? FileManager.default.removeItem(at: root) }
        let frame = try #require(d.region("r-ch01")?.scene.block("b2")?.frame)
        let pick = d.pick(PickDraft(kind: .term, source: "kocr://b1/b/1-1", text: "蒸気圧", rid: "r-ch02"))
        for target in [d.target(rid: "r-ch01", at: frame.center), .pick(rid: "r-ch02", oid: pick), .region(rid: "r-ch02")] {
            let card = UUID()
            s.append(AskCard.begin(question: "q", engine: "t", confidence: nil, targets: [target], thread: "t", sheetID: s.manifest.sheetID.rsString, in: d.region(target.rid)!.scene, oid: card))
            #expect(d.target(ofCard: card) == target)
        }
        s.append([.objDel(oid: pick)])
        #expect(s.state.objects.filter { $0.objectKind == .qa }.compactMap { d.target(ofCard: $0.oid) }.contains(.region(rid: "r-ch02")))
    }
}
