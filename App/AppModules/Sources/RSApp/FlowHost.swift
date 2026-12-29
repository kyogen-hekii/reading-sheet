import Foundation
import RSAppCore
import RSFlow
import RSFormat
import RSSpeechCore

/// 運び方の実行基盤と、画面のつなぎ（§15.7）。判定は `FlowRunner` がし、ここは事象を順に渡して、頼まれた操作を画面にさせる。
@MainActor final class FlowHost {
    private weak var screen: SheetViewController?
    private(set) var runner: FlowRunner?
    private(set) var facts = FlowFacts(today: "")
    /// 出ているチップ（古い順）
    private(set) var offers: [FlowOffer] = []
    private var watch: SheetWatch?
    private var events: AsyncStream<FlowEvent>.Continuation?
    private var refreshing: Task<Void, Never>?

    init(_ screen: SheetViewController) { self.screen = screen }

    /// 同じシートを 2 つの窓で開いているとき、運び方を動かすのは片方だけにする（同じ操作を 2 回しないため）。
    var isOwner: Bool {
        guard let screen, screen.isSheet else { return false }
        return screen.services.owns(flowOf: screen.session.manifest.sheetID, self)
    }

    // MARK: 動かす

    func start() async {
        guard runner == nil, isOwner, let screen, !screen.session.state.isReadOnly else { return }
        let services = screen.services, session = screen.session
        // 初期在庫を置けなくても、アプリに入っている分で動く。
        try? await services.flows.prepare()
        let library = await services.flows.currentLibrary(), bindings = (try? await services.flows.bindings()) ?? []
        guard runner == nil else { return }
        let sheet = SessionFlowSheet(session: session, device: services.device) { [weak screen] in
            .init(chapters: screen?.chapters.map(\.id) ?? [], isOnline: services.isOnline, budgetDayLeft: nil)
        }
        let made = FlowRunner(sheet: sheet, handler: Hands { [weak self] in await self?.perform($0, $1, $2) ?? .failed("シートを閉じました") },
                              library: library.patterns().isEmpty ? .seeds : library, systemBindings: bindings, store: services.flows)
        runner = made
        session.observe { [weak self] change in
            // 運び方の記録はシートの見た目を変えないので、組み直しの知らせには乗らない。
            // ほかの端末の変更には、何が変わったかの一覧が付かない。
            if change.source == .foreign || change.ops.contains(where: { if case .flow = $0.body { true } else { false } }) { self?.refresh() }
        }
        try? await made.attach()
        facts = makeFacts()
        watch = SheetWatch(session.state, facts)
        let (stream, input) = AsyncStream.makeStream(of: FlowEvent.self)
        events = input
        // 仕事の途中で起きたこと（型の改訂の提案ができた、など）も、同じ列に流す。
        screen.helper?.onEvent { [weak self] event in Task { @MainActor in self?.emit(event) } }
        Task { [weak self] in
            for await event in stream {
                // 1 つずつ判定する。長い操作は、この列の外で走る。
                _ = try? await made.handle(event)
                self?.refresh()
            }
        }
        emit(FlowEvents.opened(session.manifest.sheetID))
        refresh()
    }
    func stop() { events?.finish(); events = nil }

    /// 事象を流す。まだ動いていなければ、流さない（起動の途中の事象は、開いたときの復元で足りる）。
    func emit(_ event: FlowEvent) {
        if events == nil, runner == nil, isOwner, watch == nil { Task { await start() } }
        events?.yield(event)
    }
    /// 型や割り当てが、ほかの画面で変わった。
    func reload() {
        guard let runner, let flows = screen?.services.flows else { return }
        Task {
            guard let library = try? await flows.reload() else { return }
            try? await runner.update(library: library, systemBindings: (try? await flows.bindings()) ?? [])
            refresh()
        }
    }

    private func makeFacts() -> FlowFacts {
        guard let screen else { return facts }
        return SheetFacts.make(screen.session.state, .init(chapters: screen.chapters.map(\.id), isOnline: screen.services.isOnline), today: Timestamp.localDay(Date()))
    }
    /// シートが変わった。材料が増えた・赤ペンが付いた・全部の章に版ができた、を拾う。
    func sheetChanged() {
        guard let screen else { return }
        facts = makeFacts()
        for event in watch?.update(screen.session.state, facts) ?? [] { emit(event) }
        refresh()
    }
    /// 問答が一区切りした。
    func close(_ thread: String) { emit(SheetWatch.closed(thread, makeFacts())) }
    func idleSeconds() async -> Double { await runner?.parameters(.landing)["idle_s"]?.doubleValue ?? 90 }

    private func refresh() {
        refreshing?.cancel()
        refreshing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard let self, !Task.isCancelled, let runner = self.runner else { return }
            let offers = await runner.offers()
            guard !Task.isCancelled else { return }
            self.offers = offers
            self.facts = self.makeFacts()
            self.screen?.showFlow()
        }
    }

    // MARK: チップ

    func accept(_ offer: FlowOffer, option: Int? = nil) {
        offers.removeAll { $0.id == offer.id }
        screen?.showFlow()
        change("このチップは、もう使えません") { _ = try await $0.accept(offer.id, option: option) }
    }
    func dismiss(_ offer: FlowOffer) {
        offers.removeAll { $0.id == offer.id }
        screen?.showFlow()
        change("閉じられませんでした") { try await $0.dismiss(offer.id) }
    }
    /// 待ち行列に入れた操作が終わった。
    func finish(_ step: FlowInstanceID, _ result: ActionResult) {
        Task { try? await runner?.finish(step, result); refresh() }
    }
    /// 運び方を変える操作。できなければ、理由を出す。
    func change(_ failure: String, _ body: @escaping @Sendable (FlowRunner) async throws -> Void, then: @escaping @MainActor () -> Void = {}) {
        guard let runner else { return }
        Task {
            do { try await body(runner); then() } catch { screen?.toast(Self.reason(error) ?? failure) }
            refresh()
        }
    }
    static func reason(_ error: any Error) -> String? {
        switch error as? FlowError {
        case .unavailable(let why): why
        case .invalid(let issues): issues.first?.message
        default: nil
        }
    }

    // MARK: 頼まれた操作

    private struct Hands: FlowActionHandler {
        let body: @MainActor @Sendable (String, JSONObject, FlowActionContext) async -> ActionResult
        init(_ body: @escaping @MainActor @Sendable (String, JSONObject, FlowActionContext) async -> ActionResult) { self.body = body }
        func perform(_ action: String, _ args: JSONObject, _ context: FlowActionContext) async -> ActionResult { await body(action, args, context) }
    }

    private func perform(_ action: String, _ args: JSONObject, _ context: FlowActionContext) async -> ActionResult {
        guard let screen else { return .failed("シートを閉じました") }
        guard let command = AppCommand(action, args) else {
            // 結論・型の整えなどは、Claude に頼む側が受け持つ。
            guard let helper = screen.helper else { return .failed("この操作は、本のシートで使えます") }
            let result = await helper.perform(action, args, context)
            if action == "conclusion.place", case .done(let made, _, _) = result, let oid = made?["oid"]?.stringValue.flatMap(UUID.init(rsString:)) { screen.placed(conclusion: oid) }
            if action == "mindmap.update", case .done(let made, _, _) = result, let oid = made?["oid"]?.stringValue.flatMap(UUID.init(rsString:)) { screen.placed(mindmap: oid) }
            return result
        }
        switch command {
        case .startLap(let kind): return .done(["kind": .string(kind)])
        case .preload(let id):
            Task { await screen.prepare(id, isQuiet: true) }
            // 声の用意も、章が終わる前に済ませておく。
            Task { await screen.services.dictation.prepare() }
        case .afterChapter(let v): screen.afterChapter = PlayerModel.AfterChapter(rawValue: v)
        case .prefetch(let rid): screen.prefetch(rid)
        case .focus(let rid, let at): if !screen.isRecording { screen.go(to: rid, at: at) }
        case .showTray(let chapter): screen.showTray(chapter)
        case .panel(let height): screen.set(height: height)
        case .armMic: screen.isArmed = true
        case .notify(let text): screen.services.notifier.tellIfHidden(text, sheet: screen.session.manifest.sheetID)
        case .job(let kind, let scope, let batch):
            // 同じステップからは、いつも同じ名前のジョブになる。落ちてからやり直しても、仕事をする側が 2 度課金しない。
            let key = [context.id.run, context.id.sid, context.id.key, String(context.attempt)].joined(separator: "/")
            let id = "job-" + Digest.sha256Hex(Data(key.utf8)).prefix(12)
            if screen.job?.request.id == id { return .queued }
            return screen.start(JobRequest(id: id, kind: kind, scope: scope, batch: batch), step: context.id) ? .queued : .failed("前の清書が、まだ終わっていません")
        case .openPreview(let job): return screen.openPreview(job) ? .done() : .failed("この版は、版の履歴から開けます")
        case .adopt(let job): return screen.adopt(job: job) ? .done() : .failed("採用できませんでした")
        case .digest(let lap): screen.openDigest(lap)
        case .proposal(let id): return await screen.showProposal(id) ? .done() : .failed("この提案は、もう決まっています")
        case .offerSave: screen.openFlowSheet()
        case .commentary(let rid): return screen.makeCommentary(rid) ? .done() : .failed("いまは作れません")
        case .checklist(let text): screen.toaster.show(text, seconds: 12, action: Command("済んだ") {}); screen.view.setNeedsLayout()
        }
        return .done()
    }
}
