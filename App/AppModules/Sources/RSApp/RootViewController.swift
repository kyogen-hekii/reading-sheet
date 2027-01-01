import OSLog
import RSAppCore
import RSCanvas
import RSCanvasCore
import RSFormat
import RSPDF
import enum RSStore.StoreError
import UIKit

/// 起動の区切りを Instruments で測る（S10、P1）。
let launchSignposter = OSSignposter(subsystem: "ReadingSheet", category: "launch")

/// 閉じ終わってから次を開く警告。閉じる途中に重ねると、UIKit は次の画面を出さないことがある。
private final class DismissalAlertController: UIAlertController {
    var dismissed: (@MainActor () -> Void)?
    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        let done = dismissed
        dismissed = nil
        done?()
    }
}

/// 窓 1 つ分の入口（§5.4 A）。前に見ていた画面の絵と軽いインクをすぐに出し、裏でシートを開いて差し替える。
@MainActor public final class RootViewController: UIViewController, SheetRouter {
    private let services = AppServices.shared
    private var quick: QuickCanvasView?
    private(set) var current: SheetViewController?
    private var opening: Task<Void, Never>?
    private let first: Place?
    private lazy var notice = UILabel()
    /// シートが開いたらすること
    private var waiting: [@MainActor (SheetViewController) -> Void] = []
    /// 保存場所を切り替えている間、閉じておくもの
    private var parked: LaunchState?

    /// - Parameter place: 新しい窓で開くもの。無ければ、前に見ていた所
    public convenience init() { self.init(place: nil) }
    init(place: Place?) { first = place; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    public override func viewDidLoad() {
        super.viewDidLoad()
        AppActions.windows = AppActions.windows.filter { $0.root != nil } + [.init(root: self)]
        view.backgroundColor = services.settings.tone.paper.uiColor
        services.notifier.connect()
        services.notifier.onOpen = { [weak self] id in self?.arrive(at: id) }
        guard services.settings.hasFinishedSetup else {
            return embed(FirstRunController(services) { [weak self] in self?.children.forEach { $0.drop() }; self?.openFirst() })
        }
        openFirst()
    }

    private func openFirst() {
        if let first { return open(first) }
        guard let launch = services.launchState(), let id = launch.sheetID else { return openNewest() }
        guard let sheet = UUID(rsString: id) else { return open(Place(.document(id)), launch: launch) }
        // ここまでで、読むのは小さなファイルだけ。シートの op は読まない。
        let state = launchSignposter.beginInterval("quick")
        if let loaded = services.bootstrap(sheet).load(), loaded.meta.viewWidth > 0 {
            let q = QuickCanvasView(loaded, tool: launch.tool, tone: services.settings.tone, allowsFinger: services.settings.allowsFinger)
            view.addSubview(q)
            quick = q
        }
        launchSignposter.endInterval("quick", state)
        open(Place(.sheet(sheet)), launch: launch)
    }
    /// 前の画面が無いとき: いちばん新しいシート。それも無ければライブラリ。
    private func openNewest() {
        Task {
            if let newest = await services.sheets().first { return open(Place(.sheet(newest.id))) }
            openLibrary()
        }
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        quick?.frame = view.bounds
        current?.view.frame = view.bounds
        notice.frame = view.bounds
    }
    public override var childForStatusBarHidden: UIViewController? { current }

    // MARK: 開く

    func open(_ place: Place) { open(place, launch: nil) }

    private func open(_ place: Place, launch: LaunchState?) {
        // もう開いているシートなら、場所だけ動かす。
        if let current, current.shows(place) { current.land(place); return }
        opening?.cancel()
        opening = Task { [weak self] in
            guard let self else { return }
            let state = launchSignposter.beginInterval("open")
            defer { launchSignposter.endInterval("open", state) }
            do {
                let next: SheetViewController
                switch place.kind {
                case .sheet(let id): next = SheetViewController(services: services, session: try await services.sheet(id), launch: launch)
                case .book(let id, let title): next = SheetViewController(services: services, session: try await services.sheet(book: id, title: title))
                case .document(let id):
                    guard let manifest = services.store.manifest(id) else { return fail("この PDF は、もうありません") }
                    let url = services.store.sourceURL(id)
                    let reader = try PDFReader(url: url)
                    next = SheetViewController(services: services, session: try await services.document(manifest), pdf: (manifest, reader), launch: launch)
                }
                guard !Task.isCancelled else { return }
                await show(next, place)
            } catch StoreError.unknownSheet { fail("このシートは見つかりませんでした") } catch { fail("開けませんでした") }
        }
    }
    private func fail(_ why: String) {
        quick?.removeFromSuperview(); quick = nil
        guard current == nil else { current?.toast(why); return }
        notice.text = why; notice.textAlignment = .center; notice.textColor = .secondaryLabel
        view.addSubview(notice)
        openLibrary()
    }

    private func show(_ next: SheetViewController, _ place: Place) async {
        next.router = self
        // 書いている線の途中では差し替えない。ペンが離れて、線が揃うのを待つ（§5.4 の 3b）。
        while let quick, quick.isBusy { try? await Task.sleep(for: .milliseconds(30)) }
        let old = current
        await old?.suspend()
        old?.leave()
        // 待っている間に、もう 1 本書き始めているかもしれない。ここから先は、待つ所を挟まない。
        while let quick, quick.isBusy { try? await Task.sleep(for: .milliseconds(30)) }
        old?.drop()
        embed(next)
        next.view.layoutIfNeeded()
        if let quick {
            let written = quick.written
            if !written.isEmpty, let top = next.document.composed.scene.top(of: quick.meta.rid) { next.canvas.take(written, origin: top, dash: quick.dash) }
            quick.removeFromSuperview()
            self.quick = nil
        }
        notice.removeFromSuperview()
        current = next
        next.land(place, animated: false)
        services.save(next.launchState)
        launchSignposter.emitEvent("ready")
        let asked = waiting
        waiting = []
        for action in asked { action(next) }
    }
    private func embed(_ child: UIViewController) {
        addChild(child)
        child.view.frame = view.bounds
        view.insertSubview(child.view, at: 0)
        child.didMove(toParent: self)
    }

    /// 知らせから戻ったとき: そのシートを前に出す（§5.4 B）。
    private func arrive(at sheet: UUID) {
        if presentedViewController != nil { dismiss(animated: false) }
        open(Place(.sheet(sheet)))
    }

    // MARK: 行き先

    func openLibrary() { presentSheet(LibraryController(services, self), startsLarge: true) }
    func openSettings() { presentSheet(SettingsController(services), startsLarge: true) }

    func importPDF(_ data: Data, name: String) {
        Task {
            do {
                try PDFImportFailure.check(size: data.count)
                let reader = try PDFReader(data: data)
                let (manifest, _) = try await services.importDocument(data, title: reader.title ?? name, sizes: reader.sizes)
                open(Place(.document(manifest.id)))
            } catch PDFImportFailure.tooLarge { say("95MiB 以上の PDF は、履歴を GitHub へ送れるようにするため取り込めません") } catch PDFReader.Failure.locked { say("鍵の掛かった PDF は、開けません") } catch { say("PDF を取り込めませんでした") }
        }
    }
    private func say(_ text: String) {
        if let current { current.toast(text); return }
        guard presentedViewController == nil else { return tell(text) }
        let alert = DismissalAlertController(title: text, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "閉じる", style: .cancel))
        alert.dismissed = { [weak self] in self?.openLibrary() }
        presentSoon(alert)
    }

    /// PDF の切り抜きを、最後に開いていた本のシートへ（§5.3 の画面E）。
    func send(_ excerpt: PDFExcerpt) {
        let known = lastSheet
        Task {
            var target = known
            if target == nil { target = await services.sheets().first?.id }
            guard let id = target else { return say("送り先のシートがまだありません") }
            do {
                let session = try await services.sheet(id)
                lastSheet = id
                // 画面を切り替えずに置く。置いた所は、押すと見に行ける。
                let made = SheetViewController(services: services, session: session)
                made.router = self
                await show(made, Place(.sheet(id)))
                await made.receive(excerpt)
            } catch { say("シートを開けませんでした") }
        }
    }
    private var lastSheet: UUID? { get { services.lastSheet } set { services.lastSheet = newValue } }

    // MARK: 前と裏

    /// 前に出た。
    public func resume() {
        services.enterForeground()
        current?.flow.emit(FlowEvents.foreground)
        current?.resumeWaiting()
        Task { await current?.services.dictation.prepare() }
    }
    /// 裏に回る。残りの op を書き、起動用の絵を作り直す（§3.6、§4.16）。
    public func suspend() {
        // 時間が足りなければ、保存場所への移し替えをそこで切り上げる。書いたものは手元に残っていて、次に続きから移る。
        let hold = BackgroundHold("保存") { [storage = services.storage] in storage.expire() }
        Task {
            // シートの差し替え前に裏へ回ったら、仮のキャンバスの線を先に引き取る。
            await opening?.value
            current?.flow.emit(FlowEvents.background)
            await current?.suspend()
            if AppActions.isInBackground { await services.enterBackground() }
            hold.end()
        }
    }

    // MARK: 保存場所の切り替え

    /// 開いているシートを書き終えて、手放す。
    func release() async {
        await opening?.value
        guard let old = current else { return }
        parked = old.launchState
        await old.suspend()
        old.leave()
        old.asks.stop()
        await old.session.flush()
        old.drop()
        current = nil
    }
    /// 手放したものを開き直す。新しい保存場所に無ければ、いちばん新しいシートを開く。
    func takeBack() {
        guard let launch = parked else { return }
        parked = nil
        guard let id = launch.sheetID else { return openNewest() }
        guard let sheet = UUID(rsString: id) else { return open(Place(.document(id)), launch: launch) }
        Task {
            if await services.sheets().contains(where: { $0.id == sheet }) { open(Place(.sheet(sheet)), launch: launch) } else { openNewest() }
        }
    }
    public func open(url: URL) {
        let isOpen = url.startAccessingSecurityScopedResource()
        defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
        guard url.pathExtension.lowercased() == "pdf", let data = try? Data(contentsOf: url) else { return }
        importPDF(data, name: url.deletingPathExtension().lastPathComponent)
    }
    /// 起動の途中で頼まれたことは、シートが開いてからする。
    fileprivate func whenReady(_ action: @escaping @MainActor (SheetViewController) -> Void) {
        if let current { action(current) } else { waiting.append(action) }
    }
}

/// アプリの外からの頼み（ショートカット、Siri、コントロールセンター。§5.5 (e)）。
@MainActor public enum AppActions {
    fileprivate struct Window { weak var root: RootViewController? }
    fileprivate static var windows: [Window] = []
    static var roots: [RootViewController] { windows.compactMap(\.root) }
    /// 全部の窓が裏にいる。
    static var isInBackground: Bool { roots.allSatisfy { ($0.view.window?.windowScene?.activationState ?? .background) == .background } }

    /// 聞いている文を拾う。画面を出さずに済ませる。返すのは、読み上げてよい短い文。
    public static func pickNow() -> String {
        guard AppServices.shared.player.playable != nil else { return "聞いているときに使えます" }
        guard let sheet = roots.compactMap(\.current).first(where: \.isMine) else { return "この本のシートを開いてから使ってください" }
        return sheet.pickNow() ? "拾いました" : "拾えませんでした"
    }
    /// 録音を始める。アプリが前に出てから呼ぶ。
    public static func askNow() {
        let front = roots.first { $0.view.window?.windowScene?.activationState == .foregroundActive } ?? roots.last
        front?.whenReady { if !$0.isRecording { $0.beginAsking() } }
    }
}

extension UIViewController {
    fileprivate func drop() {
        willMove(toParent: nil)
        view.removeFromSuperview()
        removeFromParent()
    }
}

/// 新しい窓で開く頼み（§5.9 の複数ウィンドウ）。
@MainActor public enum SceneRequest {
    public static let activity = "jp.readingsheet.open"
    static func open(_ place: Place) {
        let a = NSUserActivity(activityType: activity)
        switch place.kind {
        case .sheet(let id): a.userInfo = ["sheet": id.rsString]
        case .document(let id): a.userInfo = ["document": id]
        case .book(let id, let title): a.userInfo = ["book": id, "title": title]
        }
        let request = UISceneSessionActivationRequest(role: .windowApplication, userActivity: a)
        UIApplication.shared.activateSceneSession(for: request)
    }
    public static func root(_ activity: NSUserActivity?) -> RootViewController {
        let info = activity?.userInfo ?? [:]
        if let id = (info["sheet"] as? String).flatMap(UUID.init(rsString:)) { return RootViewController(place: Place(.sheet(id))) }
        if let id = info["document"] as? String { return RootViewController(place: Place(.document(id))) }
        if let id = info["book"] as? String { return RootViewController(place: Place(.book(id: id, title: info["title"] as? String ?? ""))) }
        return RootViewController()
    }
}
