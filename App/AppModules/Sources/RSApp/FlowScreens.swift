import RSAppCore
import RSFlow
import RSFormat
import UIKit

extension FlowSlot {
    var title: String { switch self { case .lap: "周回"; case .typeset: "清書"; case .landing: "結論"; case .promotion: "型"; case .extra: "そのほか" } }
}
extension FlowStep.Actor {
    var title: String { switch self { case .app: "アプリ"; case .llm: "LLM"; case .user: "自分" } }
}
/// 出所の印（要件・提案・実践）。
private func badge(_ origin: JSONObject) -> String {
    switch origin["kind"]?.stringValue { case "requirement": "要件"; case "proposal": "提案"; case "practice": "実践"; case "seed": "初期在庫"; default: "" }
}
private func lapName(_ kind: String?) -> String { switch kind { case "pass": "通し"; case "deepen": "詰め"; case "reharvest": "刈り直し"; default: "" } }

/// 置き場所の決まったチップ（§15.6）。書いている間は隠れ、周回の印の数だけが残る。
final class OfferChip: UIView {
    private(set) var offer: FlowOffer
    private let button: UIButton, close: UIButton
    init(_ offer: FlowOffer, accept: @escaping @MainActor (FlowOffer, Int?) -> Void, dismiss: @escaping @MainActor (FlowOffer) -> Void) {
        self.offer = offer
        button = UIButton.text(offer.text, isFilled: true) { if offer.options.isEmpty || !offer.isQuestion { accept(offer, nil) } }
        close = UIButton.symbol("xmark", "閉じる", size: 11) { dismiss(offer) }
        super.init(frame: .zero)
        button.configuration?.titleLineBreakMode = .byTruncatingTail
        button.configuration?.cornerStyle = .capsule
        // 選択肢があれば、押すと選べる（「急がない（半額）」など）。
        if !offer.options.isEmpty { button.setMenu(isPrimary: offer.isQuestion) { offer.options.enumerated().map { n, text in Command(text) { accept(offer, n) } } } }
        close.backgroundColor = .systemGray5; close.tintColor = .label; close.layer.cornerRadius = 12
        for v in [button, close] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: min(size.width, button.sizeThatFits(size).width + 32), height: 44) }
    override func layoutSubviews() {
        super.layoutSubviews()
        button.frame = CGRect(x: 0, y: 4, width: bounds.width - 30, height: bounds.height - 8)
        close.frame = CGRect(x: bounds.width - 26, y: (bounds.height - 24) / 2, width: 24, height: 24)
    }
}

extension SheetViewController {
    /// 周回の印とチップを、今の様子に合わせる。
    func showFlow() {
        guard isViewLoaded, isSheet else { return }
        panel.show(lap: LapBadge.text(flow.facts, offers: flow.offers.count))
        let wanted = FlowRunner.visible(flow.offers)
        chips.removeAll { chip in
            if wanted.contains(where: { $0.id == chip.offer.id }) { return false }
            chip.removeFromSuperview()
            return true
        }
        for offer in wanted where !chips.contains(where: { $0.offer.id == offer.id }) {
            let chip = OfferChip(offer, accept: { [weak self] in self?.flow.accept($0, option: $1) }, dismiss: { [weak self] in self?.flow.dismiss($0) })
            view.insertSubview(chip, belowSubview: panel)
            chips.append(chip)
            hidesChips = false
        }
        placeChips()
        flowSheet?.reload()
    }
    /// 見出し帯のチップは章の見出しの右、ほかはパネルの取っ手の上に積む。
    func placeChips() {
        let floor = view.bounds.width > view.bounds.height ? view.bounds.height - view.safeAreaInsets.bottom - 48 : panel.frame.minY
        var y = floor - 52
        for chip in chips {
            chip.isHidden = hidesChips || isRecording || focusView != nil
            let size = chip.sizeThatFits(CGSize(width: min(360, stage.frame.width - 100), height: 44))
            if chip.offer.place == "region_header", let rid = chip.offer.region, let frame = document.composed.scene.frame(of: rid) {
                let r = CGRect(stage.viewport.toView(frame)).offsetBy(dx: stage.frame.minX, dy: 0)
                chip.frame = CGRect(x: min(r.maxX, stage.frame.maxX - 20) - size.width, y: r.minY, width: size.width, height: size.height)
                if r.minY < topBar.frame.maxY || r.minY > floor - 60 { chip.isHidden = true }
            } else {
                chip.frame = CGRect(x: stage.frame.minX + 12, y: y, width: size.width, height: size.height)
                y -= 48
            }
        }
    }

    func openFlowSheet() {
        guard isSheet, flow.runner != nil else { return toast("運び方は、まだ動いていません") }
        send(.openFlow)
        let sheet = FlowSheetController(self)
        flowSheet = sheet
        presentSheet(sheet)
    }
    func showTray(_ chapter: String) {
        select(chapter: chapter)
        var next = panelState
        next.tab = .figures
        set(panel: next)
        // 畳んだままでも、開いたときにすぐ出るように中身は入れておく。
        if let figures = chapterContents[chapter]?.figures { panel.figures.show(figures) }
    }
    func set(height: PanelState.Height) { var next = panelState; next.height = height; set(panel: next) }
    /// 次に行く章の絵を、先に読んでおく。
    func prefetch(_ rid: String) {
        guard let scene = document.region(rid)?.scene else { return }
        for o in scene.objects { if let sha = session.state.object(o.oid)?.asset { _ = services.images.image(sha, maxPixels: 1200) } }
    }
    func openDigest(_ lap: Int) {
        Task { [self] in
            let digest = LapDigest(lap: lap, editions: await session.editions(), document: document), names = Dictionary(services.shelf.load().entries.map { ($0.pattern.id, $0.pattern.name) }, uniquingKeysWith: { a, _ in a })
            let list = ListController(title: "\(lap) 周目のふりかえり") { [weak self] in
                [
                    RowSection("この周回で", [Row("拾い", accessory: .value("\(digest.picks)")), Row("問答", accessory: .value("\(digest.questions)")), Row("結論", accessory: .value("\(digest.conclusions)")), Row("採用した版", accessory: .value("\(digest.editions)"))]),
                    RowSection("使われた型", digest.used.map { Row(names[$0.id] ?? $0.id, $0.isCorrected ? "赤ペンが入りました" : nil, accessory: .value("\($0.sections) 節")) }),
                    RowSection("型なしで組まれ、直しなしに採用された節", footer: "押すと、その節を選んだ状態で「型にする」が開きます", digest.unnamed.map { part in
                        Row(part.title, symbol: "square.on.square.dashed", accessory: .open) { [weak self] in
                            self?.dismiss(animated: true) { [weak self] in self?.nominate(section: part.sid, in: part.rid) }
                        }
                    }),
                ].filter { !$0.rows.isEmpty }
            }
            presentSheet(list)
        }
    }
}

/// 運び方のシート（§15.6）。
final class FlowSheetController: ListController {
    private weak var host: SheetViewController?
    private var runs: [(slot: FlowSlot, run: FlowRun, definition: FlowDefinition)] = []
    private var notices: [FlowRunner.RevisionNotice] = []

    init(_ host: SheetViewController) {
        self.host = host
        super.init(title: "運び方")
        make = { [weak self] in self?.sections() ?? [] }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if navigationController?.isBeingDismissed ?? true { host?.send(.closed) }
    }
    override func reload() {
        super.reload()
        guard let runner = host?.flow.runner else { return }
        Task {
            var found: [(FlowSlot, FlowRun, FlowDefinition)] = []
            for slot in FlowSlot.standard { if let c = await runner.current(slot) { found.append((slot, c.run, c.definition)) } }
            notices = await runner.revisionNotices()
            runs = found.map { (slot: $0.0, run: $0.1, definition: $0.2) }
            super.reload()
        }
    }

    private func sections() -> [RowSection] {
        guard let host else { return [] }
        let flow = host.flow, f = flow.facts, made = f.regions.values.filter { $0.edition != nil }.count
        var out = [RowSection([
            Row(host.session.manifest.title, f.lap > 0 ? "\(f.lap) 周目 \(lapName(f.lapKind))" : "まだ周回が始まっていません").with { $0.isHeading = true },
            Row("聞いた章", accessory: .value("\(f.chaptersListened) / \(f.chaptersTotal)")), Row("版のある章", accessory: .value("\(made) / \(f.regions.count)")),
            Row("次の周回を始める", symbol: "arrow.trianglehead.clockwise") { [weak self] in self?.chooseLap() },
        ])]
        if !flow.offers.isEmpty {
            out.append(RowSection("次の一手", footer: "左へスワイプすると閉じます", flow.offers.map { offer in
                Row(offer.text, offer.isCostly ? "費用がかかります" : nil, symbol: offer.isRetry ? "arrow.clockwise" : "arrow.right.circle") { [weak self] in self?.accept(offer) }.with {
                    $0.swipe = [Command("閉じる") { [weak self] in self?.host?.flow.dismiss(offer) }]
                }
            }))
        }
        out.append(RowSection("区分", footer: "長押しで差し替え", runs.map { slot, run, definition in
            let notice = notices.first { $0.run == run.id }
            var note = "\(definition.pattern.name)　v\(run.pattern.rev)・\(badge(definition.pattern.origin))"
            if run.isPatched { note += "・この周回だけの変更あり" }
            if notice != nil { note += "・新しい版があります" }
            return Row(slot.title, note, accessory: .open) { [weak self] in self?.openSteps(slot) }.with {
                $0.menu = [Command("差し替える", "arrow.left.arrow.right") { [weak self] in self?.chooseSwap(slot) }]
                    + (notice.map { n in [Command("新しい版に乗り換える", "arrow.up.circle") { [weak self] in
                        self?.host?.flow.change("乗り換えられませんでした", { try await $0.switchTo(run: n.run, n.to, mode: .now, cause: .revision) }, then: { [weak self] in self?.reload() })
                    }] } ?? [])
                    + (run.isPatched ? [Command("この周回の運び方を残す", "tray.and.arrow.down") { [weak self] in self?.save(run, definition) }] : [])
            }
        }))
        let patched = runs.filter(\.run.isPatched)
        out.append(RowSection(patched.map { slot, run, definition in Row("この周回の「\(slot.title)」の運び方を残す", symbol: "tray.and.arrow.down") { [weak self] in self?.save(run, definition) } }
            + [Row("運び方の一覧", symbol: "list.bullet", accessory: .open) { [weak self] in if let self, let host = self.host { self.navigationController?.pushViewController(FlowListController(host), animated: true) } }]))
        return out
    }

    private func accept(_ offer: FlowOffer) {
        guard !offer.options.isEmpty else { host?.flow.accept(offer); return }
        let main = offer.isQuestion ? [] : [Command(offer.text) { [weak self] in self?.host?.flow.accept(offer) }]
        showMenu(main + offer.options.enumerated().map { n, text in Command(text) { [weak self] in self?.host?.flow.accept(offer, option: n) } }, at: CGRect(x: view.bounds.midX, y: 80, width: 1, height: 1), title: offer.title)
    }
    private func chooseLap() {
        showMenu([("pass", "通し"), ("deepen", "詰め"), ("reharvest", "刈り直し")].map { kind, name in
            Command(name) { [weak self] in self?.host?.flow.change("始められませんでした", { try await $0.startLap(kind: kind) }, then: { [weak self] in self?.reload() }) }
        }, at: CGRect(x: view.bounds.midX, y: 80, width: 1, height: 1), title: "次の周回")
    }

    // MARK: 差し替え（パターン → 範囲）

    private func chooseSwap(_ slot: FlowSlot) {
        guard let host else { return }
        Task { [self] in
            let patterns = await host.services.flows.patterns(slot).filter(FlowLibrary.isUsable)
            push("\(slot.title)を差し替える") { [weak self] in
                [RowSection(patterns.map { p in Row(p.name, "\(badge(p.origin))　\(p.description)", accessory: .open) { self?.chooseScope(slot, p) } })]
            }
        }
    }
    private func chooseScope(_ slot: FlowSlot, _ p: FlowPattern) {
        guard let host else { return }
        let today = Date(), lap = max(1, host.flow.facts.lap), week = Timestamp.localDay(today.addingTimeInterval(6 * 86_400))
        let scopes: [(String, String?, FlowBinding.Scope)] = [
            ("この周回だけ", nil, .lap(lap)), ("この本", nil, .book), ("今日から 7 日間", "\(week) まで", .period(from: Timestamp.localDay(today), to: week)), ("いつも", "ほかの本でも使います", .always),
        ]
        push("どこで使うか") { [weak self] in [RowSection(p.name, scopes.map { title, note, scope in Row(title, note) { [weak self] in self?.bind(FlowBinding(slot: slot, flow: p.id, scope: scope)) } })] }
    }
    private func bind(_ binding: FlowBinding) {
        guard let host else { return }
        navigationController?.popToViewController(self, animated: true)
        if binding.belongsToSheet {
            host.flow.change("差し替えられませんでした", { try await $0.bind(binding) }, then: { [weak self] in self?.reload() })
        } else {
            Task {
                do { try await host.services.flows.bind(binding); host.services.onFlows.send(()) } catch { host.toast("割り当てを保存できませんでした") }
                reload()
            }
        }
    }

    // MARK: ステップ

    private func openSteps(_ slot: FlowSlot) {
        guard let host, let current = runs.first(where: { $0.slot == slot }) else { return }
        navigationController?.pushViewController(StepsController(host, slot, current.definition), animated: true)
    }
    private func save(_ run: FlowRun, _ definition: FlowDefinition) {
        let done: @MainActor () -> Void = { [weak self] in self?.host?.services.onFlows.send(()); self?.host?.toast("運び方を残しました"); self?.reload() }
        showMenu([
            Command("新しい運び方として残す") { [weak self] in
                self?.ask("運び方の名前", text: definition.pattern.name + "（自分用）") { [weak self] name in
                    if !name.isEmpty { self?.host?.flow.change("残せませんでした", { _ = try await $0.save(run: run.id, as: .new(name: name)) }, then: done) }
                }
            },
            Command("「\(definition.pattern.name)」を直す") { [weak self] in self?.host?.flow.change("残せませんでした", { _ = try await $0.save(run: run.id, as: .revision) }, then: done) },
        ], at: CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1), title: "この周回の運び方を残す")
    }
}

/// 1 つの区分のステップの一覧。足す・止める・引数を変えるは、どれも「この周回だけ」の差し込みになる。
final class StepsController: ListController {
    private weak var host: SheetViewController?
    private let slot: FlowSlot
    private var definition: FlowDefinition, run: FlowRun?

    init(_ host: SheetViewController, _ slot: FlowSlot, _ definition: FlowDefinition) {
        self.host = host; self.slot = slot; self.definition = definition
        super.init(title: definition.pattern.name)
        make = { [weak self] in self?.sections() ?? [] }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    override func reload() {
        super.reload()
        guard let runner = host?.flow.runner else { return }
        Task {
            guard let c = await runner.current(slot) else { return }
            run = c.run; definition = c.definition
            super.reload()
        }
    }

    private func sections() -> [RowSection] {
        let params = definition.parameters(phase: run?.phase)
        var out = [RowSection("ステップ", footer: "長押しすると、その後にステップを足せます。ここでの変更は、この周回だけに効きます", definition.steps.map { step in
            let stopped = definition.suspended[step.sid], state = run?.instances[step.sid]?.values.max { $0.updated < $1.updated }?.state
            var note = [step.actor.title, badge(step.origin)]
            if let stopped { note.append(stopped) } else if !step.isEnabled { note.append("止めています") } else if let state { note.append(Self.name(state)) }
            return Row(step.title, note.filter { !$0.isEmpty }.joined(separator: "・"), accessory: step.isEnabled ? .none : .value("停止中")) { [weak self] in self?.edit(step) }.with {
                $0.isDimmed = !step.isEnabled || stopped != nil
                $0.menu = [Command("この後にステップを足す", "plus") { [weak self] in self?.add(after: step.sid) }]
            }
        } + [Row("ステップを足す", symbol: "plus") { [weak self] in self?.add(after: self?.definition.steps.last?.sid) }])]
        if !params.members.isEmpty {
            out.append(RowSection("引数", params.members.map { m in Row(m.key, accessory: .value(Self.text(m.value))) { [weak self] in self?.change(m.key, m.value) } }))
        }
        let patches = run?.patches ?? []
        if !patches.isEmpty {
            out.append(RowSection("この周回だけの変更", patches.map { p in
                Row(p.value.reason ?? "変更", accessory: .value("取り消す")) { [weak self] in
                    guard let self, let id = self.run?.id else { return }
                    self.host?.flow.change("取り消せませんでした", { try await $0.unpatch(run: id, p.value.id) }, then: { [weak self] in self?.reload() })
                }
            }))
        }
        if !definition.inactive.isEmpty { out.append(RowSection("使えなかった変更", definition.inactive.map { Row($0.message).with { $0.isDimmed = true } })) }
        return out
    }
    private static func name(_ s: FlowStepState) -> String {
        switch s { case .done: "済み"; case .failed: "失敗"; case .offered: "チップを出しています"; case .running: "実行中"; case .dismissed: "閉じました"; case .skipped: "とばしました"; case .expired: "期限切れ"; default: s.rawValue }
    }
    private static func text(_ v: JSONValue) -> String { v.stringValue ?? (v.boolValue.map { $0 ? "はい" : "いいえ" } ?? v.doubleValue.map { String(format: "%g", $0) } ?? "…") }

    private func patch(_ edits: [FlowEdit], _ reason: String) {
        guard let id = run?.id else { return }
        host?.flow.change("この変更は使えません", { _ = try await $0.patch(run: id, edits, reason: reason, via: .ui) }, then: { [weak self] in self?.reload() })
    }
    private func edit(_ step: FlowStep) {
        showMenu([
            step.isEnabled ? Command("この周回だけ止める", "pause", isDestructive: true) { [weak self] in self?.patch([.disable(sid: step.sid)], "「\(step.title)」を止める") }
                : Command("また動かす", "play") { [weak self] in self?.patch([.enable(sid: step.sid)], "「\(step.title)」を動かす") },
            Command("この後にステップを足す", "plus") { [weak self] in self?.add(after: step.sid) },
        ] + (step.offer.map { offer in [Command("チップの文を変える", "pencil") { [weak self] in
            self?.ask("チップの文", text: offer.text) { [weak self] text in if !text.isEmpty { self?.patch([.set(sid: step.sid, path: "offer.text", value: .string(text))], "「\(step.title)」の文を変える") } }
        }] } ?? []), at: CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1), title: step.title)
    }
    private func change(_ name: String, _ value: JSONValue) {
        let reason = "\(name) を変える"
        if let on = value.boolValue { return patch([.setParameter(name: name, value: .bool(!on))], reason) }
        ask(name, text: Self.text(value)) { [weak self] text in
            // 数だった引数には、数だけを入れる。
            let next: JSONValue? = value.doubleValue == nil ? .string(text) : Int(text).map { JSONValue($0) } ?? Double(text).map(JSONValue.double)
            if let next { self?.patch([.setParameter(name: name, value: next)], reason) } else { self?.host?.toast("数を入れてください") }
        }
    }

    private func add(after sid: String?) {
        push("足すステップ") { [weak self] in
            [
                RowSection("アプリがすること", StepAdditions.choices.map { c in Row(c.title, c.note) { [weak self] in self?.insert(after: sid, c.title) { StepAdditions.step(c, sid: $0) } } }),
                RowSection("自分ですること", footer: "章を聞き終わったときに、カードで思い出させます", [Row("文を書いて足す", symbol: "checklist") { [weak self] in
                    self?.ask("章末にすること", placeholder: "例: 見出しだけ声に出す", done: "足す") { [weak self] text in if !text.isEmpty { self?.insert(after: sid, text) { StepAdditions.checklist(text, sid: $0) } } }
                }]),
            ]
        }
    }
    private func insert(after sid: String?, _ title: String, _ make: @escaping @Sendable (String) -> FlowStep) {
        guard let id = run?.id else { return }
        navigationController?.popToViewController(self, animated: true)
        host?.flow.change("足せませんでした", { runner in
            let step = make(try await runner.nextStepID(run: id))
            _ = try await runner.patch(run: id, [.insert(after: sid, step: step)], reason: "「\(title)」を足す", via: .ui)
        }, then: { [weak self] in self?.reload(); self?.host?.toast("この周回に足しました") })
    }
}

/// 画面I 運び方の一覧。
final class FlowListController: ListController {
    private weak var host: SheetViewController?
    private let flows: FlowStore
    private var patterns: [FlowPattern] = [], bindings: [FlowRun.Stamped<FlowBinding>] = []

    init(_ host: SheetViewController) {
        self.host = host; flows = host.services.flows
        super.init(title: "運び方の一覧")
        make = { [weak self] in self?.sections() ?? [] }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    override func reload() {
        super.reload()
        Task {
            patterns = await flows.patterns()
            bindings = (try? await flows.bindings()) ?? []
            super.reload()
        }
    }
    private func sections() -> [RowSection] {
        FlowSlot.allCases.compactMap { slot in
            let own = patterns.filter { $0.slot == slot }
            return own.isEmpty ? nil : RowSection(slot.title, own.map { p in
                Row(p.name, "\(badge(p.origin))・v\(p.rev)　\(p.description)", accessory: .open) { [weak self] in self?.open(p) }.with { $0.isDimmed = !FlowLibrary.isUsable(p) }
            })
        } + (bindings.isEmpty ? [] : [RowSection("期間・いつもの割り当て", footer: "左へスワイプすると外れます", bindings.map { b in
            let scope = switch b.value.scope { case .always: "いつも"; case .period(let from, let to): "\(from) 〜 \(to)"; case .book: "この本"; case .lap(let n): "\(n) 周目" }
            return Row(patterns.first { $0.id == b.value.flow }?.name ?? b.value.flow, "\(b.value.slot.title)・\(scope)").with {
                $0.swipe = [Command("外す", isDestructive: true) { [weak self] in self?.write { try await $0.unbind(b.value.id) } }]
            }
        })])
    }
    private func write(_ body: @escaping @Sendable (FlowStore) async throws -> Void) {
        Task {
            do { try await body(flows); host?.services.onFlows.send(()) } catch { host?.toast(FlowHost.reason(error) ?? "保存できませんでした") }
            reload()
        }
    }
    private func open(_ p: FlowPattern) {
        push(p.name) { [weak self] in
            let isActive = p.status == .active
            return [
                RowSection([Row(p.description).with { $0.isDimmed = true }, Row("状態", accessory: .value(isActive ? "使えます" : p.status == .candidate ? "候補" : "止めています"))]),
                RowSection("ステップ", p.steps.map { s in Row(s.title, [s.actor.title, badge(s.origin)].filter { !$0.isEmpty }.joined(separator: "・")).with { $0.isDimmed = !s.isEnabled } }),
                RowSection("版の履歴", p.changelog.reversed().map { c in Row("v\(c["rev"]?.intValue ?? 0)", c["reason"]?.stringValue) }),
                RowSection([
                    Row("名前を変える", symbol: "pencil") { [weak self] in
                        self?.ask("名前", text: p.name) { [weak self] name in if !name.isEmpty { self?.save(p, "名前を変えた") { $0.name = name } } }
                    },
                    Row(isActive ? "一時停止" : "使えるようにする", symbol: isActive ? "pause" : "play") { [weak self] in self?.save(p, isActive ? "一時停止" : "使えるようにした") { $0.status = isActive ? .paused : .active } },
                    Row("複製", symbol: "plus.square.on.square") { [weak self] in
                        self?.save(p, "複製") { q in
                            q.parents = [["flow": .string(p.id), "rev": JSONValue(p.rev)]]; q.id = RSID.dated("wf"); q.key = nil; q.name = p.name + "（写し）"; q.rev = 0; q.status = .active; q.changelog = []
                        }
                    },
                ]),
            ].filter { !$0.rows.isEmpty }
        }
    }
    private func save(_ p: FlowPattern, _ reason: String, _ change: @escaping @Sendable (inout FlowPattern) -> Void) {
        navigationController?.popToViewController(self, animated: true)
        write { store in
            var next = p
            change(&next)
            _ = try await store.save(next, expectedHash: try await store.hash(of: next.id), reason: reason)
        }
    }
}
