import RSAppCore
import RSCanvasCore
import RSExport
import RSFlow
import RSFormat
import UIKit

/// 進んでいる（または確かめるのを待っている）清書・赤ペン・型の適用。1 つの窓で、一度に 1 つ。
struct RunningJob {
    var request: JobRequest
    var state = SheetScreen.Job.preparing
    var editions: [Edition] = []
    /// 運び方のどのステップから始めたか。終わったら知らせる
    var step: FlowInstanceID?
    var task: Task<Void, Never>?
    var kind: SheetScreen.JobKind { request.kind }
}

/// 清書・赤ペン・型の適用（§5.8、§7.7）。
extension SheetViewController {
    /// 範囲を選んで「清書」。押したらすぐ走る（費用が予算に掛かるときだけ、確かめる）。
    func startJob(_ kind: SheetScreen.JobKind, _ scope: JobScope, pattern: String? = nil) {
        // 型を当てるときは、先に型を選ぶ（§5.8）。
        if kind == .pattern, pattern == nil {
            let list = PatternListController(self, picks: { [weak self] entry in
                self?.dismiss(animated: true)
                self?.startJob(.pattern, scope, pattern: entry.pattern.id)
            })
            return presentSheet(list, startsLarge: true)
        }
        start(JobRequest(kind: kind, scope: scope, pattern: pattern))
    }

    /// - Returns: 始められなければ false（もう 1 つ走っている）
    @discardableResult func start(_ request: JobRequest, step: FlowInstanceID? = nil) -> Bool {
        if let job, case .error = job.state { closeJob() }
        guard job == nil else { toast("前の清書が、まだ終わっていません"); return false }
        clearSelection()
        job = RunningJob(request: request, step: step)
        send(.job(request.kind, request.scope))
        refreshJob()
        run(confirmed: false)
        return true
    }

    /// ジョブの帯のボタン（実行・もう一度・見る）。
    func runJob() {
        switch job?.state {
        case .confirm: run(confirmed: true)
        case .error: run(confirmed: false)
        case .preview: openPreview()
        default: break
        }
    }
    private func run(confirmed: Bool) {
        guard let request = job?.request else { return }
        job?.task?.cancel()
        set(.running(0), .jobRun)
        // 画面を離れても、少しの間は続ける。長いものは、仕事をする側（RSLLM）が裏で受け取る。
        let hold = BackgroundHold("清書")
        let events = services.jobs.run(request, state: session.state, confirmed: confirmed)
        job?.task = Task { [weak self] in
            defer { hold.end() }
            for await event in events {
                guard let self, !Task.isCancelled, self.job?.request.id == request.id else { return }
                switch event {
                case .progress(let p): self.set(.running(p), .jobProgress(p))
                case .needsConfirm(let usd): return self.set(.confirm(costUSD: usd), .jobNeedsConfirm(usd))
                case .failed(let why): return self.failed(why)
                case .preview(let editions): return self.ready(editions)
                }
            }
            if let self, !Task.isCancelled, self.job?.request.id == request.id { self.failed("途中で止まりました") }
        }
    }
    private func set(_ state: SheetScreen.Job, _ event: ScreenEvent) {
        job?.state = state
        send(event)
        refreshJob()
    }
    /// 画面の状態が変わらなくても（書きながら待っているとき）、帯は新しくする。
    private func refreshJob() {
        if let job { jobBar.show(job.kind, job.state) }
        jobBar.isHidden = job == nil
        view.setNeedsLayout()
    }
    private func failed(_ why: String) {
        set(.error(why), .jobFailed(why))
        if let step = job?.step { flow.finish(step, .failed(why)); job?.step = nil }
    }
    private func ready(_ editions: [Edition]) {
        guard !editions.isEmpty, let job else { return failed("版ができませんでした") }
        self.job?.editions = editions
        // 書いている間にできたら、画面を奪わずに知らせるだけにする。
        let isWatching: Bool = if case .job = screen { true } else { false }
        set(.preview, .jobReady)
        Task { [self] in
            // 版のファイルはここで書く。採用しなかった版も、履歴で比べられる（§7.7 の 5）。
            for e in editions { do { _ = try await session.writeEdition(e) } catch { return failed("版を保存できませんでした") } }
            if let step = job.step { flow.finish(step, .done(["job": .string(job.request.id)])); self.job?.step = nil }
            for e in editions { flow.emit(FlowEvents.edition("job.preview.ready", e.meta, job: job.request.id)) }
            services.notifier.tellIfHidden("清書ができました", sheet: session.manifest.sheetID)
            if isWatching, presentedViewController == nil { openPreview() } else { toast("清書ができました", action: Command("見る") { [weak self] in self?.openPreview() }) }
        }
    }

    /// - Parameter id: 運び方の「開く」から来たとき、どのジョブか
    @discardableResult func openPreview(_ id: String? = nil) -> Bool {
        guard let job, job.state == .preview, id == nil || id == job.request.id else { return false }
        let changes = job.editions.map { e in PreviewController.Change(edition: e, plan: Result { try document.preview(e) }) }
        let preview = PreviewController(self, changes, onAdopt: { [weak self] chosen in self?.adopt(chosen) }, onDiscard: { [weak self] in self?.closeJob() })
        let nav = UINavigationController(rootViewController: preview)
        nav.modalPresentationStyle = .fullScreen
        if presentedViewController != nil { dismiss(animated: false) }
        presentSoon(nav)
        return true
    }
    /// 運び方が自動で採用する（WS3 の T6）。不変条件に掛かったら、採用しない。
    func adopt(job id: String) -> Bool {
        guard let job, job.request.id == id, job.state == .preview else { return false }
        return adopt(job.editions)
    }

    /// 選んだ版を採用する。1 回の undo で 1 つずつ戻る。
    @discardableResult private func adopt(_ editions: [Edition]) -> Bool {
        guard let job else { return false }
        var done: [Edition] = []
        for e in editions {
            do { try document.adopt(e); done.append(e) } catch { toast("「\(document.region(e.meta.rid)?.title ?? e.meta.rid)」は、手書きを失うおそれがあるので採用しませんでした") }
        }
        send(.jobAdopted)
        self.job = nil
        refreshJob()
        for e in done { flow.emit(FlowEvents.edition("edition.adopted", e.meta, job: job.request.id)) }
        if done.count == editions.count, let first = done.first {
            go(to: first.meta.rid)
            toast(done.count == 1 ? "版を採用しました" : "\(done.count) 章の版を採用しました", action: Command("取り消す") { [weak self] in for _ in done { self?.undo() } })
        }
        return !done.isEmpty
    }

    func closeJob() {
        job?.task?.cancel()
        if let step = job?.step { flow.finish(step, .failed("やめました")) }
        job = nil
        send(.jobClosed)
        refreshJob()
    }
}

/// 裏に回っても、終わるまでの間だけ動かしてもらう。
@MainActor final class BackgroundHold {
    private var id = UIBackgroundTaskIdentifier.invalid
    init(_ name: String) { id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in MainActor.assumeIsolated { self?.end() } } }
    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// 採用する前の見比べ（画面B の Job.Preview）。前と後を、スワイプか上の切り替えで行き来する。
final class PreviewController: UIViewController, UIScrollViewDelegate {
    struct Change { var edition: Edition; var plan: Result<EditionAdoption, any Error> }
    private weak var host: SheetViewController?
    private let changes: [Change], onAdopt: ([Edition]) -> Void, onDiscard: () -> Void
    private var index = 0, chosen: Set<Int>
    private let scroll = UIScrollView(), before = UIImageView(), after = UIImageView()
    private let side = UISegmentedControl(items: ["前", "後"]), note = UILabel(), wait = UIActivityIndicatorView(style: .large)
    private lazy var use = UIButton.text("この章を採用する") { [weak self] in self?.toggle() }
    private var drawing: Task<Void, Never>?

    init(_ host: SheetViewController, _ changes: [Change], onAdopt: @escaping ([Edition]) -> Void, onDiscard: @escaping () -> Void) {
        self.host = host; self.changes = changes; self.onAdopt = onAdopt; self.onDiscard = onDiscard
        chosen = Set(changes.indices.filter { if case .success = changes[$0].plan { true } else { false } })
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        scroll.delegate = self; scroll.maximumZoomScale = 4
        note.numberOfLines = 0; note.font = .preferredFont(forTextStyle: .footnote); note.textColor = .secondaryLabel
        for v in [before, after] { v.contentMode = .scaleToFill; scroll.addSubview(v) }
        for v in [scroll, note, use, wait] { view.addSubview(v) }
        side.selectedSegmentIndex = 1
        side.addAction(UIAction { [weak self] _ in self?.showSide() }, for: .valueChanged)
        navigationItem.titleView = side
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "やめる", primaryAction: UIAction { [weak self, onDiscard] _ in self?.dismiss(animated: true) { onDiscard() } })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: "採用", primaryAction: UIAction { [weak self, onAdopt] _ in
            guard let self else { return }
            let editions = self.chosen.sorted().map { self.changes[$0].edition }
            // 閉じ終えたとき、この画面はもう無いかもしれない。渡す先だけを持っておく。
            self.dismiss(animated: true) { onAdopt(editions) }
        })
        for direction in [UISwipeGestureRecognizer.Direction.left, .right] {
            let swipe = UISwipeGestureRecognizer()
            swipe.direction = direction
            swipe.onFire { [weak self] _ in
                guard let self else { return }
                self.side.selectedSegmentIndex = direction == .left ? 1 : 0
                self.showSide()
            }
            view.addGestureRecognizer(swipe)
        }
        if changes.count > 1 {
            toolbarItems = [
                UIBarButtonItem(title: "前の章", primaryAction: UIAction { [weak self] _ in self?.turn(-1) }), UIBarButtonItem(systemItem: .flexibleSpace),
                UIBarButtonItem(title: "次の章", primaryAction: UIAction { [weak self] _ in self?.turn(1) }),
            ]
            navigationController?.isToolbarHidden = false
        }
        show()
    }
    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaInsets, w = view.bounds.width, h = note.sizeThatFits(CGSize(width: w - 140 - 32, height: 200)).height + 16
        let bar = CGRect(x: 0, y: view.bounds.height - safe.bottom - max(48, h), width: w, height: max(48, h))
        note.frame = CGRect(x: 16, y: bar.minY + 8, width: w - 140 - 32, height: bar.height - 16)
        use.frame = CGRect(x: w - 156, y: bar.minY, width: 144, height: bar.height)
        scroll.frame = CGRect(x: 0, y: safe.top, width: w, height: bar.minY - safe.top)
        wait.center = scroll.center
        layoutPictures()
    }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { side.selectedSegmentIndex == 0 ? before : after }

    private func turn(_ d: Int) { index = min(changes.count - 1, max(0, index + d)); show() }
    private func toggle() { if chosen.remove(index) == nil { chosen.insert(index) }; describe() }

    private func describe() {
        let c = changes[index], title = host?.document.region(c.edition.meta.rid)?.title ?? c.edition.meta.rid
        switch c.plan {
        case .success(let plan):
            var text = "\(title)（\(index + 1) / \(changes.count)）　動く手書き \(plan.moved) 本"
            if !plan.orphans.isEmpty { text += "　行き先が見つからず、余白置き場に移るもの \(plan.orphans.count) 件" }
            note.text = text
            use.isHidden = changes.count == 1
        case .failure: note.text = "\(title)　この版は、手書きを全部は引き継げないので採用できません"; use.isHidden = true
        }
        use.configuration?.title = chosen.contains(index) ? "採用する ✓" : "採用しない"
        navigationItem.rightBarButtonItem?.isEnabled = !chosen.isEmpty
        view.setNeedsLayout()
    }
    private func show() {
        describe()
        drawing?.cancel()
        before.image = nil; after.image = nil
        guard let host, case .success(let plan) = changes[index].plan else { return }
        wait.startAnimating()
        let rid = changes[index].edition.meta.rid, old = host.document.region(rid)
        drawing = Task { [weak self] in
            let new = await host.picture(of: plan.preview)
            guard let self, !Task.isCancelled else { return }
            self.after.image = new
            self.wait.stopAnimating()
            self.layoutPictures(); self.showSide()
            if let old { let image = await host.picture(of: old); if !Task.isCancelled { self.before.image = image; self.layoutPictures() } }
        }
    }
    private func layoutPictures() {
        guard scroll.zoomScale == 1 else { return }
        for v in [before, after] { if let s = v.image?.size, s.width > 0 { v.frame = CGRect(x: 0, y: 0, width: scroll.bounds.width, height: s.height * scroll.bounds.width / s.width) } }
        scroll.contentSize = CGSize(width: scroll.bounds.width, height: (side.selectedSegmentIndex == 0 ? before : after).frame.height)
    }
    private func showSide() {
        scroll.setZoomScale(1, animated: false)
        before.isHidden = side.selectedSegmentIndex != 0; after.isHidden = side.selectedSegmentIndex == 0
        layoutPictures()
    }
}

extension SheetViewController {
    /// リージョン 1 つの絵（印刷層・カード・手書きの全部）。
    func picture(of region: ComposedRegion, limit: Double = 7000) async -> UIImage? {
        let scene = SheetScene(regions: [region.scene], width: region.scene.width)
        let records = Dictionary(region.strokes.compactMap { s in session.ink(s.sid).map { (s.sid, $0) } }, uniquingKeysWith: { a, _ in a })
        let sheet = ExportSheet(title: region.title, scene: scene, regions: [region.scene.rid: region.stage], records: records, images: services.images.immediate)
        // 長い章でも、2 枚並べてメモリに収まる大きさにする。
        let png = await SheetExporter().png(sheet, area: Rect2D(0, 0, region.scene.width, region.scene.height), scale: min(2, limit / max(1, region.scene.height)))
        return png.flatMap(UIImage.init(data:))
    }
}
