import Foundation
import RKTypeset
import RSCanvasCore
import RSFlow
import RSFormat
import RSObjectsCore
import Testing

@testable import RSAppCore

private func run(_ events: [ScreenEvent], from start: SheetScreen = .write) -> SheetScreen { events.reduce(start) { $0.next($1) } }

@Suite struct 画面の状態 {
    @Test func 問いは書き起こしから答えまで進み_書くに戻る() {
        #expect(run([.mic]) == .ask(.recording))
        #expect(!run([.mic]).allowsInk)
        #expect(run([.mic, .transcriptReady, .firstToken]) == .ask(.streaming))
        #expect(run([.mic, .transcriptReady, .firstToken]).allowsInk)
        #expect(run([.mic, .transcriptReady, .firstToken, .askDone]) == .write)
        #expect(run([.mic, .mic]) == .ask(.sending))  // もう一度押すと確定
        #expect(run([.mic, .micCancelled]) == .write && run([.mic, .transcriptEmpty]) == .write)
    }
    @Test func 送れなかった問いは_送るかやめるかを選べる() {
        for (event, state) in [(ScreenEvent.askQueued, SheetScreen.Ask.queued), (.askFailed("x"), .error("x")), (.askNeedsConfirm(0.4), .confirm(costUSD: 0.4))] {
            let stuck = run([.mic, .transcriptReady, event])
            #expect(stuck == .ask(state))
            #expect(stuck.next(.askSend) == .ask(.sending) && stuck.next(.askDismissed) == .write && stuck.next(.mic) == .ask(.recording))
        }
    }
    @Test func 清書はプレビューを経て採用する() {
        let preview = run([.job(.typeset, .region("r")), .jobRun, .jobProgress(0.5), .jobReady])
        #expect(preview == .job(.typeset, .region("r"), .preview) && !preview.allowsInk)
        #expect(preview.next(.jobAdopted) == .write && preview.next(.jobClosed) == .write)
        #expect(run([.job(.typeset, .sheet), .jobNeedsConfirm(3), .jobRun]) == .job(.typeset, .sheet, .running(0)))
    }
    @Test func 選択_赤ペン_全体_型にする() {
        #expect(run([.selected, .openNominate, .closed]) == .select)
        #expect(run([.selected, .tool(.pen)]) == .write && run([.selected, .tool(.lasso)]) == .select)
        #expect(run([.tool(.akapen), .job(.akapen, .region("r"))]) == .job(.akapen, .region("r"), .preparing))
        #expect(run([.tool(.akapen), .tool(.pen)]) == .write)
        #expect(run([.zoom(isOverview: true), .zoom(isOverview: false)]) == .write)
    }
    @Test func 表に無い出来事では変わらない() {
        #expect(run([.jobReady, .firstToken, .askDone, .closed]) == .write)
        #expect(run([.mic, .job(.typeset, .sheet)]) == .ask(.recording))
    }

    @Test func 常に出ているUIは画面の5パーセント以下() {
        #expect(Chrome.share(width: 744, height: 1133, showsBar: false) <= 0.05)
        #expect(Chrome.share(width: 744, height: 1133, showsBar: true) <= 0.085)
        #expect(Chrome.panelHeight(.middle, viewHeight: 1000) == 450)
        #expect(Chrome.lift(pointY: 700, panelTop: 600) == 180 && Chrome.lift(pointY: 100, panelTop: 600) == 0)
    }
    @Test func 上のバーは2本目の線から隠れる() {
        var bar = BarVisibility()
        bar.strokeEnded(); #expect(bar.isVisible)
        bar.strokeEnded(); #expect(!bar.isVisible)
        bar.tapped(atTop: true); #expect(bar.isVisible)
        bar.scrolled(); #expect(!bar.isVisible)
    }
    @Test func 待っている間も_書く手と次の問いは止まらない() {
        for waiting in [SheetScreen.ask(.streaming), .ask(.queued), .ask(.error("x")), .job(.typeset, .sheet, .running(0.4))] {
            #expect(waiting.next(.mic) == .ask(.recording) && waiting.next(.selected) == .select && waiting.next(.openFlow) == .flow && waiting.allowsInk)
            #expect(waiting.next(.tool(.akapen)) == .akapen && waiting.next(.tool(.eraser)) == waiting)
        }
        // 録音中と、答えを決めてもらう間は、ほかのことに移らない
        #expect(SheetScreen.ask(.recording).next(.selected) == .ask(.recording) && SheetScreen.job(.typeset, .sheet, .preview).next(.mic) == .job(.typeset, .sheet, .preview))
        // 裏で終わった清書は、知らせを押すとプレビューに入る
        #expect([ScreenEvent.job(.typeset, .sheet), .jobRun, .jobReady].reduce(SheetScreen.write) { $0.next($1) } == .job(.typeset, .sheet, .preview))
        #expect(SheetScreen.select.next(.askDone) == .select && SheetScreen.select.next(.askSend) == .ask(.sending))
    }
    @Test func パネルの取っ手() {
        var p = PanelState()
        #expect(p.height(draggedBy: -80, velocity: 0) == .middle && p.height(draggedBy: 10, velocity: 0) == .folded)
        p.height = .large
        #expect(p.height(draggedBy: 5, velocity: 900) == .middle && p.height(draggedBy: -90, velocity: 0) == .large)
    }

    @Test func 起動すると前と同じ所を開く() {
        func region(_ rid: String, _ h: Double) -> RegionScene { RegionScene(rid: rid, eid: nil, width: 595, height: h, bands: [.picks: Rect2D(0, 100, 595, 50)], blocks: [], objects: []) }
        let zoom = ZoomModel(viewWidth: 744, viewHeight: 1133), scene = SheetScene(regions: [region("a", 900), region("b", 2000)])
        var launch = LaunchState()
        launch.rid = "b"; launch.offsetInRegion = 300; launch.scale = 2
        #expect(LaunchTarget.restore(launch, scene: scene, zoom: zoom).offset == Point2D(0, 924 + 300))
        // 前のリージョンが伸びていても、b の同じ所
        #expect(LaunchTarget.restore(launch, scene: SheetScene(regions: [region("a", 1500), region("b", 2000)]), zoom: zoom).offset.y == 1524 + 300)
        launch.rid = "x"
        #expect(LaunchTarget.restore(launch, scene: scene, zoom: zoom).offset == .zero && LaunchTarget.restore(launch, scene: scene, zoom: zoom).rid == "a")
        #expect(LaunchTarget.offset(rid: "b", at: .pickStrip, scene: scene, zoom: zoom, scale: 2, visibleHeight: 1133) == Point2D(0, 924 + 84))
        // 下の端より先へは行かない
        #expect(LaunchTarget.offset(rid: "b", at: .end, scene: scene, zoom: zoom, scale: 2, visibleHeight: 100)?.y == scene.height - 1133 / 2)
    }

    @Test func 答えに追従する移動は最小限() {
        let view = Rect2D(0, 100, 300, 400)
        #expect(LaunchTarget.follow(answer: Rect2D(0, 200, 300, 50), target: nil, viewport: view) == 0)
        #expect(LaunchTarget.follow(answer: Rect2D(0, 480, 300, 50), target: Rect2D(0, 300, 300, 20), viewport: view) == 54)
        // 両方は入らない: 答えの下の端が見えるようにする
        #expect(LaunchTarget.follow(answer: Rect2D(0, 200, 300, 600), target: Rect2D(0, 100, 300, 20), viewport: view) == 324)
    }
}

/// 決めた順に出来事を返す、LLM の代わり。
private struct Script: AskService {
    var events: [AskEvent]
    var confirmedEvents: [AskEvent] = []
    func ask(_ request: AskRequest, state: SheetState, confirmed: Bool) -> AsyncStream<AskEvent> {
        AsyncStream { c in (confirmed ? confirmedEvents : events).forEach { c.yield($0) }; c.finish() }
    }
}

@MainActor @Suite struct 問いの進行 {
    private func start(_ service: any AskService) async throws -> (LocalSheetSession, AskCoordinator, UUID, () -> [ScreenEvent]) {
        let s = try await JournalStore(applicationSupport: temporary(), vaultID: "v").openSheet(bookID: "b", title: "本", chapters: [("ch01", "一")], device: device)
        let c = AskCoordinator(session: s, service: service), card = UUID()
        final class Box { var events: [ScreenEvent] = [] }
        let box = Box()
        c.onEvent = { event, _ in box.events.append(event) }
        let region = SheetComposer().compose(s.state, ComposerResources()).region("r-ch01")!.scene
        c.begin(AskRequest(card: card, question: "これなんだっけ", target: .region(rid: "r-ch01")),
                card: AskCard.begin(question: "これなんだっけ", engine: "test", confidence: 0.9, targets: [.region(rid: "r-ch01")], thread: "t1", sheetID: "s", in: region, oid: card))
        return (s, c, card, { box.events })
    }
    private func settle(_ c: AskCoordinator, _ card: UUID) async { while c.isRunning(card) { await Task.yield() } }

    @Test func 答えが固定され_1回のundoでカードごと消える() async throws {
        let (s, c, card, events) = try await start(Script(events: [.delta("蒸気圧"), .delta("です"), .done(cites: ["kocr://b/b/1-1"], model: "m", xid: "x1", costUSD: 0.01)]))
        #expect(s.state.object(card) != nil)  // 送る前に、もう出ている
        await settle(c, card)
        let o = try #require(s.state.object(card))
        #expect(o.text("a.state") == "done" && o.text("a.smd") == "蒸気圧です" && o.text("a.model") == "m")
        #expect(events() == [.firstToken, .askDone] && c.streaming.isEmpty)
        s.undo()
        #expect(s.state.object(card) == nil && !s.canUndo)
        try? FileManager.default.removeItem(at: s.url)
    }
    @Test func つながっていなければ送信待ちで残る() async throws {
        let (s, c, card, events) = try await start(OfflineAskService())
        await settle(c, card)
        #expect(s.state.object(card)?.text("a.state") == "queued" && events() == [.askQueued])
        c.service = Script(events: [.delta("はい"), .done(cites: [], model: "m", xid: "x", costUSD: nil)])
        c.resend(card, confirmed: false)
        await settle(c, card)
        #expect(s.state.object(card)?.text("a.smd") == "はい")
        s.undo()
        #expect(s.state.objects.isEmpty)  // 送り直しても、1 つの行為のまま
        try? FileManager.default.removeItem(at: s.url)
    }
    @Test func 予算を超えたら確かめてから送り_途中で切れたら書けた分を残す() async throws {
        let (s, c, card, events) = try await start(Script(events: [.needsConfirm(costUSD: 0.5)], confirmedEvents: [.delta("途中まで")]))
        await settle(c, card)
        #expect(events() == [.askNeedsConfirm(0.5)])
        c.resend(card, confirmed: true)
        await settle(c, card)
        let o = try #require(s.state.object(card))
        #expect(o.text("a.state") == "error" && o.text("a.smd") == "途中まで")
        try? FileManager.default.removeItem(at: s.url)
    }
    @Test func 作り直すと_同じカードに新しい答えが入り_1回のundoで元の答えに戻る() async throws {
        let (s, c, card, _) = try await start(Script(events: [.delta("一"), .done(cites: [], model: "m", xid: "x1", costUSD: nil)]))
        await settle(c, card)
        c.service = Script(events: [.delta("二"), .done(cites: [], model: "m", xid: "x2", costUSD: nil)])
        c.restart(AskRequest(card: card, question: "これなんだっけ", target: .region(rid: "r-ch01"), options: .deep))
        #expect(s.state.object(card)?.text("a.smd") == "")
        await settle(c, card)
        #expect(s.state.object(card)?.text("a.smd") == "二" && s.state.objects.count == 1)
        s.undo()
        #expect(s.state.object(card)?.text("a.smd") == "一" && s.state.object(card)?.text("a.state") == "done")
        try? FileManager.default.removeItem(at: s.url)
    }
    @Test func 対象の決め方の順() {
        var t = AskTargeting()
        let now = Date(), pasted = AskCard.Target.object(rid: "r", oid: UUID()), playing = AskCard.Target.figure(rid: "r", bid: nil, uri: "kocr://b/fig/f1")
        #expect(t.decide(explicit: nil, playing: nil, current: "r") == .region(rid: "r"))
        t.recent = .init(target: pasted, at: now.addingTimeInterval(-59))
        #expect(t.decide(explicit: nil, playing: playing, current: "r", now: now) == pasted)
        t.recent = .init(target: pasted, at: now.addingTimeInterval(-61))
        #expect(t.decide(explicit: nil, playing: playing, current: "r", now: now) == playing)
        #expect(t.decide(explicit: .region(rid: "q"), playing: playing, current: "r", now: now) == .region(rid: "q"))
    }
}

@MainActor @Suite struct 運び方とのつなぎ {
    /// 初期在庫で実際に使われる操作のうち、画面が受け持つものは全部読める。
    @Test func 初期在庫の操作を読める() {
        #expect(AppCommand("sheet.focus", ["rid": "r-ch03", "at": "pick_strip"]) == .focus(rid: "r-ch03", at: .pickStrip))
        #expect(AppCommand("typeset.run", ["scope": ["kind": "section", "rid": "r", "sid": "s1"]]) == .job(.typeset, .section(rid: "r", sid: "s1"), batch: false))
        #expect(AppCommand("typeset.run", ["scope": ["kind": "sheet"], "batch": true]) == .job(.typeset, .sheet, batch: true))
        #expect(AppCommand("typeset.adopt", ["job": "j1"]) == .adopt(job: "j1"))
        #expect(AppCommand("typeset.run", ["scope": ["kind": "?"]]) == nil && AppCommand("mindmap.update", [:]) == nil)
        var unread: Set<String> = []
        let mine: Set<String> = ["lap.start", "player.preload", "player.set", "sheet.prefetch", "sheet.focus", "tray.show", "panel.set", "mic.arm", "notify.local", "digest.show", "proposal.show", "flow.offer_save"]
        for pattern in FlowLibrary.seeds.patterns(nil) {
            walk(pattern.json) { action, args in
                guard mine.contains(action) else { return }
                // 変数（$event.…）は、実行のときに文字列か数に変わる。
                var filled = args
                for m in args.members where m.value.stringValue?.hasPrefix("$") == true { filled[m.key] = m.key == "lap" ? 1 : "x" }
                if AppCommand(action, filled) == nil { unread.insert(action + " \(args)") }
            }
        }
        #expect(unread == [])
    }
    private func walk(_ v: RSFormat.JSONValue, _ found: (String, JSONObject) -> Void) {
        if let a = v["action"]?.stringValue { found(a, v["args"]?.objectValue ?? [:]) }
        for m in v.objectValue?.members ?? [] { walk(m.value, found) }
        for x in v.arrayValue ?? [] { walk(x, found) }
    }

    @Test func 状態から条件の値を作る() async throws {
        let s = try await JournalStore(applicationSupport: temporary(), vaultID: "v").openSheet(bookID: "b", title: "本", chapters: [("ch01", "一"), ("ch02", "二")], device: device)
        defer { try? FileManager.default.removeItem(at: s.url) }
        s.append([.lapStart(lap: 1, kind: "pass")])
        s.append([SheetFacts.heard("ch01", lap: 1)])
        s.append(ObjectFactory.pick(PickDraft(kind: .term, source: "kocr://b/b/1-1", text: "語", rid: "r-ch01"), order: 0))
        s.append([.edAdopt(rid: "r-ch01", eid: EditionMeta.originalIDPrefix + "ch01-0123456789abcdef", prev: nil)])
        let f = SheetFacts.make(s.state, .init(), today: "2027-01-02")
        #expect(f.lap == 1 && f.lapKind == "pass" && f.chaptersListened == 1 && f.chaptersTotal == 2)
        #expect(f.regions["r-ch01"]?.materialSinceEdition == 1 && f.regions["r-ch01"]?.phase == "material" && f.sheetPhase == "draft")
    }

    @Test func 初期在庫が_章の終わりにノートの場面を用意する() async throws {
        actor Hands: FlowActionHandler {
            var commands: [AppCommand] = []
            func perform(_ action: String, _ args: JSONObject, _ context: FlowActionContext) async -> ActionResult {
                guard let c = AppCommand(action, args) else { return .failed("未対応") }
                commands.append(c); return .done()
            }
        }
        let s = try await JournalStore(applicationSupport: temporary(), vaultID: "v").openSheet(bookID: "b", title: "本", chapters: [("ch01", "一"), ("ch02", "二")], device: device)
        defer { try? FileManager.default.removeItem(at: s.url) }
        let hands = Hands(), runner = FlowRunner(sheet: SessionFlowSheet(session: s, device: device) { .init(chapters: ["ch01", "ch02"]) }, handler: hands)
        try await runner.attach()
        for moment in [FlowEvents.ChapterMoment.started, .nearEnd, .ended] {
            _ = try await runner.handle(FlowEvents.chapter(moment, "ch01", chapters: ["ch01", "ch02"], state: s.state)); await runner.settle()
        }
        let commands = await hands.commands
        #expect(s.state.currentLap?.number == 1 && s.state.currentLap?.kind == "pass")  // 周回の op は RSFlow が自分で書く
        #expect(commands.contains { if case .focus("r-ch01", _) = $0 { true } else { false } })
        #expect(commands.contains(.panel(.folded)) && commands.contains(.armMic))
        #expect(!s.canUndo)
    }

    @Test func 事象の引数は_語彙のとおりに揃う() async throws {
        let s = try await JournalStore(applicationSupport: temporary(), vaultID: "v").openSheet(bookID: "b", title: "本", chapters: [("ch01", "一"), ("ch02", "二")], device: device)
        defer { try? FileManager.default.removeItem(at: s.url) }
        let draft = PickDraft(kind: .term, source: "kocr://b/b/1-1", text: "語", rid: "r-ch01")
        let meta = EditionMeta(eid: "e1", rid: "r-ch01", sheetID: UUID(), createdAt: "", lap: nil, lapKind: nil, parent: nil, reason: .typeset)
        let made = [
            FlowEvents.chapter(.ended, "ch02", chapters: [], state: s.state), FlowEvents.entered("r-ch02", from: "r-ch01", state: s.state), FlowEvents.picked(UUID(), draft),
            FlowEvents.edition("edition.adopted", meta, job: "j"), FlowEvents.opened(s.manifest.sheetID), FlowEvents.foreground, FlowEvents.background,
        ]
        for event in made {
            let known = try #require(FlowVocab.events.first { $0.name == event.name })
            #expect(Set(known.parameters.map(\.name)) == Set(event.args.members.map(\.key)), "\(event.name)")
        }
        #expect(made[0].args["is_last"] == true && made[0].args["next_rid"] == .null && made[0].args["index"] == 2)
        var facts = FlowFacts(today: "2027-01-01")
        facts.lap = 1; facts.chaptersListened = 5; facts.chaptersTotal = 12
        #expect(LapBadge.text(facts, offers: 0) == "1周 5/12" && LapBadge.text(facts, offers: 2) == "1周 5/12 ・2")
    }
}

@Suite struct 閲覧用の要約 {
    @Test func 版_問答_拾い_手書きが入る() throws {
        var state = SheetState(), author = OpAuthor(clock: HLC(device: device))
        func put(_ b: [OpBody]) { let g = author.beginGroup(); state.merge(b.map { author.op($0, grp: g, lap: 1) }) }
        let card = UUID(), sha = String(repeating: "a", count: 64)
        let doc = PrintDoc(eid: "e1", rid: "r-ch03", chapterID: "ch03", sections: [Section(sid: "s1", head: Head(num: "1", style: .boxed, text: "（飽和）蒸気圧"), blocks: [
            Block(Meta("b1"), .p(smd: "…液体が蒸発できる圧力には[[box:限界]]がある。[^kocr://b0042/b/41-3]")),
            Block(Meta("b2"), .lead(sym: "➡", smd: "この限界圧力を[[box:飽和蒸気圧]]と言う。")),
            Block(Meta("b3"), .fig(Fig(ref: "kocr://b0042/fig/f0041-1", size: .M))),
        ])])
        put([.lapStart(lap: 1, kind: "pass")])
        put([.regionAdd(RegionAdd(rid: "r-ch03", kind: "chapter", chapterID: "ch03", title: "第3章 蒸気圧", order: "a1")), .edAdopt(rid: "r-ch03", eid: "e1", prev: nil),
             .assetAdd(AssetAdd(sha256: sha, ext: "png", bytes: 1)),
             .objAdd(ObjectAdd(oid: card, kind: "qa", rid: "r-ch03", anchor: RSFormat.Anchor(.block(rid: "r-ch03", eid: "e1", bid: "b2", dx: 0, dy: 0, figure: nil)), size: [539, 0], z: "a0",
                               props: ["q": ["text": "これなんだっけ"], "a": ["state": "done", "smd": "蒸気圧のこと。"], "vis": "shown"])),
             .edInsert(EditionInsert(rid: "r-ch03", eid: "e1", iid: "i", after: "b2", kind: "qa", ref: card, height: nil))])
        put(ObjectFactory.pick(PickDraft(kind: .term, source: "kocr://b0042/b/1-1", text: "潜熱", rid: "r-ch03"), order: 0))
        var r = ComposerResources()
        r.docs["e1"] = doc; r.figures["kocr://b0042/fig/f0041-1"] = sha
        let md = SheetMarkdown.make(manifest: SheetManifest(bookID: "b0042", title: "蒸気圧の本", device: device), state: state, resources: r, handwriting: ["r-ch03": ["温度一定ならこれ"]])
        let lines = md.split(separator: "\n").map(String.init)
        #expect(lines[0] == "# 蒸気圧の本（book_id: b0042）")
        #expect(lines.contains("## 第3章 蒸気圧（r-ch03 ／ 版 e1 ／ 1周目）") && lines.contains("### 1 （飽和）蒸気圧"))
        #expect(lines.contains("…液体が蒸発できる圧力には【限界】がある。") && lines.contains("➡ この限界圧力を【飽和蒸気圧】と言う。"))
        #expect(lines.contains("![f0041-1](../assets/\(sha).png)") && lines.contains("- 拾い: 潜熱") && lines.contains("✍ 手書き（文字起こし）: 温度一定ならこれ"))
        let q = try #require(lines.firstIndex { $0.hasPrefix("> Q（1周目 ") }), lead = try #require(lines.firstIndex { $0.hasPrefix("➡") })
        #expect(q == lead + 1 && lines[q].hasSuffix("これなんだっけ ― A: 蒸気圧のこと。"))
    }
}
