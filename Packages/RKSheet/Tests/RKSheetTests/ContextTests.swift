import Foundation
import RSFormat
import RSStore
import Testing

@testable import RKSheet

@Suite("問いの文脈") struct ContextTests {
    private let room: Room, sheet: BookSheet
    init() throws {
        room = try Room()
        sheet = try room.open()
    }
    private func builder(_ rid: String = "r-ch01", _ handwriting: @escaping @Sendable (Set<UUID>) -> [String] = { _ in [] }) -> AskContextBuilder {
        let clock = room.clock
        return AskContextBuilder(sheet: sheet, book: SampleBook(), region: rid, handwriting: handwriting, now: { clock.ms })
    }
    private func near(_ context: SheetContext) -> [String] {
        (context.detail["near"]?.arrayValue ?? []).compactMap { $0["uri"]?.stringValue }
    }

    @Test(arguments: [
        (1, false, false, "T0 T1 T3"), (1, true, false, "T0 T1 T2 T3"), (2, false, false, "T0 T1 T2 T3"), (3, true, false, "T0 T1 T2 T3"),
        (1, false, true, "T0 T1 T3 T4"), (2, true, true, "T0 T1 T3 T4"),
    ]) func 層の既定は周回と対象で決まる(_ lap: Int, _ figure: Bool, _ whole: Bool, _ want: String) {
        #expect(ContextTier.plan(lap: lap, hasFigure: figure, wholeBook: whole).map(\.rawValue).joined(separator: " ") == want)
    }

    /// §6.3 の文脈 JSON の形
    @Test func 図への問いは図と出てくる所の前後と章を渡す() throws {
        try sheet.startLap(1)
        try sheet.pick(PickDraft(.term, source: at("11-4"), text: "飽和蒸気圧"), in: "r-ch01")
        try sheet.ask([at("11-4")], "蒸気圧って？", "気体になろうとする圧力。\nくわしくは…")
        let context = builder().context(for: [ContextTarget(fig("f0011-1"), marks: [.init(1, u: 0.5, v: 0.25)])])
        #expect(context.tiers == [.target, .near, .chapter, .card])
        #expect(context.scope == ["kocr://b0042/ch/ch01"])
        #expect(context.images == [URL(filePath: "/books/f0011-1.png")])
        #expect(context.detail["targets"] == [
            [
                "kind": "figure", "uri": "kocr://b0042/fig/f0011-1", "caption": "図1 容器", "internal_text": "気体",
                "marks": [["n": 1, "u": 0.5, "v": 0.25]],
            ]
        ])
        #expect(near(context) == (2...8).map { at("11-\($0)").description })
        #expect(context.detail["lap"] == 1)
        #expect(context.detail["lap_kind"] == "pass")
        #expect(context.detail["rid"] == "r-ch01")
        #expect(context.detail["recent_qa"] == [["q": "蒸気圧って？", "a_head": "気体になろうとする圧力。"]])
        #expect(context.detail["picks"] == [["pk": "term", "text": "飽和蒸気圧", "lap": 1]])
        #expect(context.detail["handwriting_near"] == [])
        #expect(context.detail.objectValue?.members.map(\.key) == ["lap", "lap_kind", "rid", "targets", "near", "recent_qa", "picks", "handwriting_near"])
        let pack = try #require(context.pack)
        #expect(pack.hasPrefix("# 題ch01（ch01）\n[11-0] 1章の0番目の文。\n"))
        #expect(pack.hasSuffix("## 図\n- f0011-1（11-5 の後） 図1 容器｜図の中の文字: 気体"))
    }

    @Test func 一周目の文への問いは章を入れず本全体では全章を入れる() {
        let light = builder().context(for: [ContextTarget(at("11-0"))])
        #expect(light.pack == nil && light.scope.isEmpty)
        #expect(near(light) == ["11-1", "11-2", "11-3"].map { at($0).description })
        #expect(light.first?["text"] == "1章の0番目の文。")
        // 本を開いただけで周回がまだ無ければ、1 周目の通しとして扱う
        #expect(light.detail["lap"] == 1 && light.detail["lap_kind"] == "pass")
        let whole = builder().context(for: [], wholeBook: true)
        #expect(whole.scope == ["kocr://b0042/ch/ch01", "kocr://b0042/ch/ch02", "kocr://b0042/ch/ch03"])
        #expect(whole.pack?.contains("# 題ch03（ch03）") == true)
        #expect(whole.detail["targets"] == [] && whole.detail["near"] == [])
    }

    @Test func 印刷のブロックは前の版のものでもその版の文を渡す() throws {
        try sheet.typeset("e-1", at: room.clock.ms, [block("b1", "p", "前の一"), block("b2", "p", "前の二", src: [at("11-3")]), block("b3", "p", "前の三")])
        try sheet.typeset("e-2", at: room.clock.ms, [block("b2", "p", "今の二")])
        func target(_ eid: String?) -> SheetContext { builder().context(for: [ContextTarget(.printed(sheet: sheet.sheetID, rid: "r-ch01", bid: "b2", eid: eid))]) }
        let old = target("e-1")
        #expect(old.first?["text"] == "前の二")
        #expect(old.first?["src"] == ["kocr://b0042/b/11-3"])
        #expect((old.detail["near"]?.arrayValue ?? []).map { $0["text"] } == ["前の一", "前の三"])
        #expect(target(nil).first?["text"] == "今の二")
    }

    @Test func 拾いと貼った画像と問答を対象にできる() throws {
        try sheet.startLap(1)
        let pick = try sheet.pick(PickDraft(.term, source: at("11-4"), text: "飽和蒸気圧"), in: "r-ch01")
        let first = builder().context(for: [ContextTarget(.object(pick))])
        #expect(first.first?["kind"] == "pick")
        #expect(first.first?["text"] == "飽和蒸気圧")
        #expect(near(first) == ["11-1", "11-2", "11-3", "11-4", "11-5", "11-6", "11-7"].map { at($0).description })

        let hash = try sheet.session.writeAsset(Data("絵".utf8), ext: "png"), image = UUID()
        try sheet.session.perform([
            .assetAdd(AssetAdd(sha256: hash, ext: "png", bytes: 3)),
            .objAdd(ObjectAdd(
                oid: image, kind: "image", rid: "r-ch01", anchor: inBand("r-ch01", .free), size: [100, 100], z: "a1",
                props: ["asset": .string(hash), "origin": ["kind": "photo", "resolved": .string(at("21-0").description)]])),
        ])
        let second = builder().context(for: [ContextTarget(.object(image)), ContextTarget(.object(image))])
        #expect(second.images.count == 1)
        #expect(second.images.first.flatMap { try? Data(contentsOf: $0) } == Data("絵".utf8))
        #expect(near(second).contains(at("21-0").description))

        let card = try sheet.ask([.object(pick)], "一", "いち")
        try sheet.session.perform([.objSet(oid: card, set: ["props.turns.2": ["q": ["text": "二"], "a": ["smd": "に\nさらに", "state": "done"]]])])
        try sheet.session.perform([.objSet(oid: card, set: ["props.turns.3": ["q": ["text": "三"], "a": ["smd": "", "state": "streaming"]]])])
        let third = builder().context(for: [ContextTarget(.object(card))])
        #expect(third.first?["text"] == "一\nいち\n二\nに\nさらに\n三")
        // 答えの済んだ往復だけを、直近の問答に入れる
        #expect(third.detail["recent_qa"] == [["q": "一", "a_head": "いち"], ["q": "二", "a_head": "に"]])
    }

    @Test func 直近の問答は今の章の五つまで() throws {
        for n in 0..<7 { try sheet.ask([], "問\(n)") }
        try sheet.ask([], in: "r-ch02", "よそ")
        let qa = builder().context(for: []).detail["recent_qa"]?.arrayValue ?? []
        #expect(qa.compactMap { $0["q"]?.stringValue } == ["問2", "問3", "問4", "問5", "問6"])
    }

    @Test func 対象のブロックに付いた手書きだけを読み取りに渡す() throws {
        try sheet.typeset("e-1", at: room.clock.ms, [block("b1", src: [at("11-1")]), block("b2")])
        let on = UUID(), off = UUID(), clock = room.clock
        try sheet.session.perform(
            [(on, "b1"), (off, "b2")].map { .inkAdd(InkAdd(sid: $0, chunk: "", rid: "r-ch01", anchor: onBlock("e-1", $1))) },
            strokes: [on, off].map(stroke))
        let builder = AskContextBuilder(
            sheet: sheet, book: SampleBook(), region: "r-ch01", handwriting: { $0 == [on] ? ["なぜ？"] : ["違う"] }, now: { clock.ms })
        #expect(builder.context(for: [ContextTarget(.printed(sheet: sheet.sheetID, rid: "r-ch01", bid: "b1", eid: "e-1"))]).detail["handwriting_near"] == ["なぜ？"])
        #expect(builder.context(for: [ContextTarget(at("11-1"))]).detail["handwriting_near"] == ["なぜ？"])
        #expect(builder.context(for: [ContextTarget(at("11-8"))]).detail["handwriting_near"] == [])
    }

    /// 1 文字でも変わると章パックのキャッシュまで無駄になる（§6.4）。
    @Test func 本のカードは周回か版が変わるか一時間使わないまで同じ() throws {
        try sheet.startLap(1)
        try sheet.pick(PickDraft(.term, source: at("11-4"), text: "飽和蒸気圧"), in: "r-ch01")
        func card() -> String { builder().context(for: []).card }
        let first = card()
        #expect(first == "書名: 定量分析\n今の周回: 1（pass）\n目次:\n- ch01 題ch01\n- ch02 題ch02\n- ch03 題ch03\n拾った用語: 飽和蒸気圧")
        try sheet.pick(PickDraft(.term, source: at("11-5"), text: "沸点"), in: "r-ch01")
        room.clock.advance(hour - second)
        #expect(card() == first)
        room.clock.advance(hour - second)
        #expect(card() == first)
        room.clock.advance(hour)
        let later = card()
        #expect(later.hasSuffix("拾った用語: 飽和蒸気圧、沸点"))
        try sheet.typeset("e-1", at: room.clock.ms, [block("b1")])
        #expect(card().contains("- ch01 題ch01 — 蒸気圧\n"))
        try sheet.startLap(2)
        #expect(card().contains("今の周回: 2（deepen）"))
    }

    @Test func ツールは端末の中だけで本を引く() throws {
        let builder = builder("r-ch02")
        let all = try builder.runTool("search_book", ["query": "飽和", "scope": "book"]).json.arrayValue ?? []
        #expect(all.compactMap { $0["uri"]?.stringValue } == ["11-4", "21-4", "31-4"].map { at($0).description })
        let one = try builder.runTool("search_book", ["query": "飽和", "scope": "chapter"]).json.arrayValue ?? []
        #expect(one.compactMap { $0["uri"]?.stringValue } == [at("21-4").description])
        #expect(try builder.runTool("search_book", ["query": "番目"]).json.arrayValue?.count == 8)
        #expect(try builder.runTool("get_blocks", ["uris": ["kocr://b0042/b/11-0", "kocr://b0042/b/99-9"]]).json == [["uri": "kocr://b0042/b/11-0", "text": "1章の0番目の文。"]])
        let figure = try builder.runTool("get_figure", ["fig_id": "f0021-1"])
        #expect(figure.json["caption"] == "図2 容器")
        #expect(figure.image == URL(filePath: "/books/f0021-1.png"))
    }

    @Test(arguments: [
        ("search_book", [:], .badInput("query が無い")), ("get_blocks", ["uris": []], .badInput("uris が無い")),
        ("get_blocks", ["uris": ["kocr://b0042/b/99-9"]], .notFound("kocr://b0042/b/99-9")), ("get_figure", ["fig_id": "f9"], .notFound("f9")),
        ("rm", [:], .unknownTool("rm")),
    ] as [(String, JSONValue, ContextToolError)]) func ツールの誤りは理由を返す(_ name: String, _ input: JSONValue, _ error: ContextToolError) {
        #expect(throws: error) { try builder().runTool(name, input) }
    }

    /// §15.3.3 の 1
    @Test func 結論の候補は対象から順に十二件まで() throws {
        try sheet.typeset("e-1", at: room.clock.ms, [block("b1", "p", "蒸気圧とは"), block("b2", "p", "沸点とは"), block("b3", "p", "終わり")])
        let pick = try sheet.pick(PickDraft(.term, source: at("11-4"), text: "沸点"), in: "r-ch02")
        func printed(_ bid: String) -> SourceRef { .printed(sheet: sheet.sheetID, rid: "r-ch01", bid: bid, eid: "e-1") }
        try sheet.ask([printed("b1")], "番目", "沸点の話", thread: "th-1")
        let found = builder().conclusionCandidates(thread: "th-1")
        #expect(found.prefix(4).map(\.ref) == [printed("b1"), printed("b2"), printed("b3"), .object(pick)])
        #expect(found.prefix(5).map(\.kind) == ["block", "block", "block", "pick", "book"])
        #expect(found.count == 12)
        #expect(Set(found.map(\.ref)).count == 12)
        #expect(builder().conclusionCandidates(thread: "th-9").isEmpty)
    }
}

func stroke(_ sid: UUID) -> StrokeRecord {
    let ramp = (0..<3).map(Float.init)
    return StrokeRecord(
        sid: sid, inkType: "pen", color: [0, 0, 0, 1], seed: 1, createdAt: 1, x: ramp, y: ramp, time: ramp, width: ramp.map { _ in 2 },
        height: ramp.map { _ in 2 }, opacity: ramp.map { _ in 1 }, force: ramp.map { _ in 0.5 }, azimuth: ramp, altitude: ramp)
}
extension SheetContext {
    /// 最初の対象
    var first: JSONValue? { detail["targets"]?.arrayValue?.first }
}
