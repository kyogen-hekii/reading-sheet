import RKListen
import RSAppCore
import RSAppLink
import RSCanvas
import RSCanvasCore
import RSFlow
import RSFormat
import RSObjects
import RSObjectsCore
import RSPDF
import RSSpeechCore
import UIKit

/// 開く先。
struct Place {
    enum Kind: Equatable { case sheet(UUID), book(id: String, title: String), document(String) }
    var kind: Kind
    var rid: String?
    var at = AppCommand.FocusPoint.header
    /// 着いた先で光らせるもの（`b/<bid>` か `o/<oid>`）
    var target: String?
    init(_ kind: Kind, rid: String? = nil, at: AppCommand.FocusPoint = .header, target: String? = nil) { self.kind = kind; self.rid = rid; self.at = at; self.target = target }
}

/// 画面の行き来。窓ごとに 1 つ（`RootViewController`）。
@MainActor protocol SheetRouter: AnyObject {
    func open(_ place: Place)
    func openLibrary()
    func openSettings()
    /// PDF から切り抜いたものを、今の本のシートに入れる
    func send(_ excerpt: PDFExcerpt)
    func importPDF(_ data: Data, name: String)
}

/// 画面B（シート）と画面E（PDF 文書）。紙をいっぱいに広げ、UI は全部その上に重ねる（§5.1.2）。
///
/// 何が起きたら何に移るかは `SheetScreen`、何が op になるかは `SheetDocument` が決める。ここは、それを画面につなぐだけにする。
@MainActor final class SheetViewController: UIViewController {
    let services: AppServices
    let document: SheetDocument
    /// PDF 文書のとき
    let pdf: (manifest: PDFDocManifest, reader: PDFReader)?
    weak var router: (any SheetRouter)?
    var session: any SheetSession { document.session }
    var isSheet: Bool { pdf == nil }
    /// PDF のページはいつも元の白い紙で出すので、その上の線も明るい紙の色にする。暗い紙の色では、黒いペンが白くなって見えない。
    var tone: PaperTone { isSheet ? services.settings.tone : .light }

    let stage = SheetStageView()
    let canvas: CanvasController
    let asks: AskCoordinator
    lazy var flow = FlowHost(self)

    let topBar = TopBar(), minimap = MinimapView(), mic = MicButton(), panel = PanelView(), transcript = TranscriptView()
    /// バーを戻すタップを受ける、画面の上端（指でも書く設定のとき）
    private let topEdge = UIButton(type: .custom)
    private static let edgeHeight: CGFloat = 24
    let toaster = Toaster(), commandBar = CommandBar(), jobBar = JobBar(), placeLabel = PlaceLabel()
    var focusView: FocusView?
    var editor: UIView?
    var palette: RadialPalette?
    var heldRelay: AnyObject?
    /// 作っているマインドマップか音声解説
    var making: Task<Void, Never>?
    /// 聞いている音声解説
    var heard: UUID?
    var historyBar: HistoryBar?
    var zoomWindow: ZoomWindowView?

    // 状態
    private(set) var screen = SheetScreen.write
    private(set) var tool = ToolState()
    private var toolBeforeEraser: ToolState.Mode?
    /// Pencil のダブルタップで戻る道具
    var previousTool: ToolState?
    /// スペースを押している間
    var spaceHold: Task<Void, Never>?
    private var bar = BarVisibility()
    var panelState = PanelState()
    private var micPlace: CGPoint?
    /// マイクをすぐ使える（章を聞き終えた直後）
    var isArmed = false { didSet { showScreen() } }
    /// ペンが紙に付いている。付いている間は、ほかの端末の変更を画面に入れない
    private var isPenDown = false
    /// 最後に触った所（シートの座標）。貼るもの・置くものは、この近くに置く
    var lastTouch: Point2D?
    /// 投げ縄で囲んだ、印刷のブロック
    var circled: CircledBlocks?
    /// 今いるリージョン
    private(set) var here: String?
    /// 目次などから動かしている先。短い章では画面中央が次の章に入るので、移動中は中央から選び直さない
    private var navigationTarget: (rid: String, token: UUID)?

    /// PDF のページの縮小版
    var thumbnails: [Int: UIImage] = [:]

    // 問い（+Ask）
    var recording: Task<Void, Never>?
    var draft = AskDraft()
    var targeting = AskTargeting()
    var threads = AskThreads()
    var isFollowing = true
    var idleWatch: Task<Void, Never>?
    // 清書（+Jobs）
    var job: RunningJob?
    /// 問い・清書・結論を Claude に頼む相手。PDF 文書では nil
    let helper: SheetAssistant?
    /// 待たせてあった仕事を片付けているところ
    var settling: Task<Void, Never>?
    // 聞く（+Listen）
    var chapters: [BookChapter] = []
    var chapterContents: [String: BookChapterContent] = [:]
    var chapterID: String?
    var loadingChapter: Task<Void, Never>?
    /// 音声を作っている章と、その進み
    var preparing: String?
    var audioProgress: Double?
    /// 運び方が決めた、章末の振る舞い。無ければ設定に従う
    var afterChapter: PlayerModel.AfterChapter?
    // 運び方（FlowScreens）
    var chips: [OfferChip] = []
    var hidesChips = false
    weak var flowSheet: FlowSheetController?
    // 書き残し
    private var saving: Task<Void, Never>?
    private var viewing: Task<Void, Never>?
    private var restores: LaunchState?
    private var isLaidOut = false

    init(services: AppServices, session: any SheetSession, pdf: (manifest: PDFDocManifest, reader: PDFReader)? = nil, launch: LaunchState? = nil) {
        self.services = services; self.pdf = pdf
        if let pdf { services.images.register(document: pdf.manifest.id, services.store.sourceURL(pdf.manifest.id)) }
        document = SheetDocument(session: session, kind: pdf.map { .pages(source: $0.manifest.id) } ?? .sheet, composer: services.composer(),
                                 measure: { url in (try? Data(contentsOf: url, options: .mappedIfSafe)).flatMap(PictureFile.size) })
        canvas = CanvasController(stage: stage, renderer: services.renderer(pdf == nil ? services.settings.tone : .light), plan: services.canvasPlan)
        helper = services.helper(for: session)
        asks = AskCoordinator(session: session, service: helper ?? OfflineAskService())
        restores = launch
        tool = launch?.tool ?? ToolState()
        chapterID = launch?.chapterID
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    // MARK: 組み立て

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        for v in [stage, topEdge, placeLabel, minimap, commandBar, jobBar, transcript, toaster, mic, panel, topBar] { view.addSubview(v) }
        connectCanvas()
        connectChrome()
        connectAsking()
        connectListening()
        addInputInteractions()

        document.onChange = { [weak self] _ in self?.recomposed() }
        session.holdMerges { [weak self] in self?.isPenDown ?? false }
        services.onImages.add(self) { [weak self] in self?.canvas.imagesArrived(); self?.focusView?.imagesArrived() }
        services.onSettings.add(self) { [weak self] in self?.apply($0) }
        services.onFlows.add(self) { [weak self] in self?.flow.reload() }
        services.onOnline.add(self) { [weak self] in self?.resumeWaiting() }
        apply(services.settings)
        recomposed()
        setTool(tool)
        panel.show(panelState)
        Task {
            await document.load()
            await loadChapters()
            if isSheet { await flow.start(); resumeWaiting() }
            if services.dictation.readiness == .unprepared { await services.dictation.prepare() }
        }
    }

    private func connectCanvas() {
        canvas.record = { [weak self] in self?.session.ink($0) }
        canvas.onLocalChange = { [weak self] bodies, records in self?.session.append(bodies, ink: records, group: .new) }
        canvas.onSelection = { [weak self] s in self?.selected(s) }
        canvas.onLasso = { [weak self] polygon in
            guard let self else { return }
            // 印刷のブロックだけを囲んだときも、選んだことにする。
            self.circled = self.isSheet ? self.document.blocks(circledBy: polygon) : self.document.area(circledBy: polygon)
            self.canvas.mark(self.circled?.frame, in: self.circled?.rid ?? "")
            if self.circled != nil { self.send(.selected); self.showCommands() }
        }
        canvas.onViewport = { [weak self] in self?.moved($0) }
        canvas.onPencil = { [weak self] isDown in
            guard let self else { return }
            self.isPenDown = isDown
            if isDown {
                self.isArmed = false
                self.palette?.removeFromSuperview()
                // 書いている手の近くに、チップを出しておかない。
                if !self.chips.isEmpty { self.hidesChips = true; self.placeChips() }
            } else {
                self.bar.strokeEnded(); self.showBar()
                self.scheduleSave()
            }
        }
        canvas.onTap = { [weak self] rid, p in self?.tapped(rid, p) }
        canvas.onPoint = { [weak self] n, rid, p in self?.pointed(n, rid, p) }
        canvas.onCircle = { [weak self] rid, points in self?.pointed(circle: points, rid) }
        canvas.onEraserLift = { [weak self] in
            guard let self, let mode = self.toolBeforeEraser else { return }
            var t = self.tool
            t.mode = mode
            self.setTool(t)
        }
        stage.onDrag = { [weak self] in
            guard let self else { return }
            self.navigationTarget = nil
            self.isFollowing = false
            self.bar.scrolled(); self.showBar()
        }
        stage.undoTap.onFire { [weak self] g in if g.state == .ended { self?.undo() } }
        stage.redoTap.onFire { [weak self] g in if g.state == .ended { self?.redo() } }
        stage.press.onFire { [weak self] g in if let self, g.state == .began { self.pressed(at: g.location(in: self.stage)) } }
    }

    private func connectChrome() {
        topEdge.accessibilityLabel = "上のバーを出す"
        stage.onTopTap = { [weak self] in self?.bar.tapped(atTop: true); self?.showBar() }
        topEdge.addAction(UIAction { [weak self] _ in self?.bar.tapped(atTop: true); self?.showBar() }, for: .touchUpInside)
        topBar.onLibrary = { [weak self] in self?.router?.openLibrary() }
        topBar.onTitle = { [weak self] in self?.open(panel: .contents) }
        topBar.onUndo = { [weak self] in self?.undo() }
        topBar.onRedo = { [weak self] in self?.redo() }
        topBar.onHistory = { [weak self] in self?.openHistoryBar() }
        topBar.onTool = { [weak self] in self?.choose($0) }
        topBar.onEditPen = { [weak self] n, source in self?.editPen(n, from: source) }
        topBar.insertMenu = { [weak self] in self?.insertCommands() ?? [] }
        topBar.moreMenu = { [weak self] in self?.moreCommands() ?? [] }
        topBar.show(title: session.manifest.title)

        minimap.onScrub = { [weak self] y in
            guard let self else { return }
            let v = self.stage.viewport
            self.stage.move(to: Point2D(v.offset.x, y - v.visible.height / 2), animated: false)
        }
        minimap.onPick = { [weak self] rid in self?.go(to: rid) }
        panel.onState = { [weak self] in self?.set(panel: $0) }
        panel.onLap = { [weak self] in self?.openFlowSheet() }
        panel.contents.sections = []
        mic.onMove = { [weak self] p in self?.micPlace = p; self?.view.setNeedsLayout() }
        jobBar.onRun = { [weak self] in self?.runJob() }
        jobBar.onClose = { [weak self] in self?.closeJob() }
        commandBar.isHidden = true
    }

    // MARK: 置き場所

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = view.bounds.size, safe = view.safeAreaInsets, isWide = size.width > size.height
        let isDocked = isWide && services.settings.docksPanel && size.width >= CGFloat(Chrome.dockWidth) && panelState.height != .folded
        let side = CGFloat(Chrome.sidePanelWidth)

        stage.frame = isDocked ? CGRect(x: side, y: 0, width: size.width - side, height: size.height) : view.bounds
        let height = panelState.height == .folded ? CGFloat(Chrome.handleHeight) + safe.bottom : CGFloat(Chrome.panelHeight(panelState.height, viewHeight: Double(size.height)))
        if isWide {
            // 横持ちでは、左に置く。畳めば、左下の取っ手だけになる。
            let h = panelState.height == .folded ? height : size.height - safe.top
            panel.frame = CGRect(x: 0, y: size.height - h, width: side, height: h)
        } else {
            panel.frame = CGRect(x: 0, y: size.height - height, width: size.width, height: height)
        }
        let floor = isWide ? size.height - safe.bottom : panel.frame.minY
        stage.bottomInset = isWide ? 0 : height

        let barHeight = safe.top + CGFloat(Chrome.barHeight)
        stage.topInset = barHeight
        topBar.frame = CGRect(x: stage.frame.minX, y: bar.isVisible ? 0 : -barHeight - 4, width: stage.frame.width, height: barHeight)
        // 指でも書く設定では、上端のタップも「書く」に取られる。バーを隠している間だけ、上端を空けておく。
        topEdge.frame = CGRect(x: stage.frame.minX, y: 0, width: stage.frame.width, height: safe.top + Self.edgeHeight)
        topEdge.isHidden = bar.isVisible || !services.settings.allowsFinger
        placeLabel.sizeToFit()
        placeLabel.bounds.size = CGSize(width: placeLabel.bounds.width + 24, height: 24)
        placeLabel.center = CGPoint(x: stage.frame.midX, y: (bar.isVisible ? barHeight : safe.top) + 20)
        let map = CGFloat(minimap.isExpanded ? MinimapModel.expandedWidth : MinimapModel.width)
        minimap.frame = CGRect(x: size.width - map, y: safe.top + 4, width: map, height: max(0, floor - safe.top - 8))

        let m = CGFloat(Chrome.micSize), rest = CGPoint(x: size.width - m / 2 - 20, y: floor - m / 2 - 14)
        let p = micPlace ?? rest
        mic.bounds = CGRect(x: 0, y: 0, width: m, height: m)
        mic.center = CGPoint(x: min(size.width - m / 2 - 12, max(m / 2 + 4, p.x)), y: min(rest.y, max(barHeight + m / 2, p.y)))
        let room = CGRect(x: stage.frame.minX + 12, y: 0, width: stage.frame.width - 24, height: size.height)
        transcript.frame = CGRect(x: room.minX, y: floor - 80 - 76, width: min(560, room.width - m - 24), height: 76)
        let toast = toaster.sizeThatFits(room.size)
        toaster.frame = CGRect(x: room.midX - toast.width / 2, y: floor - toast.height - 12, width: toast.width, height: toast.height)
        jobBar.frame = CGRect(x: room.midX - min(520, room.width) / 2, y: floor - 64 - 12, width: min(520, room.width), height: 60)
        focusView?.frame = view.bounds
        historyBar?.frame = CGRect(x: room.midX - min(520, room.width) / 2, y: floor - 80 - 12, width: min(520, room.width), height: 80)
        if let zoomWindow { let h = size.height * ZoomWindow.share; zoomWindow.frame = CGRect(x: stage.frame.minX, y: floor - h, width: stage.frame.width, height: h) }
        placeCommands()
        placeChips()

        if !isLaidOut, size.width > 0 { isLaidOut = true; view.layoutIfNeeded(); restorePlace() }
    }

    /// パネルに隠れない所の、下の端。横持ちではパネルが左に来るので、画面の下まで見えている。
    var floor: Double { Double(view.bounds.width > view.bounds.height ? view.bounds.height - view.safeAreaInsets.bottom : panel.frame.minY) }

    /// 選んだものの上に置く。上に場所が無ければ、下に。
    private func placeCommands() {
        guard !commandBar.isHidden, let box = canvas.selectionBounds ?? circledFrame else { return }
        let r = CGRect(stage.viewport.toView(box)).offsetBy(dx: stage.frame.minX, dy: 0), size = commandBar.sizeThatFits(CGSize(width: view.bounds.width - 16, height: 0))
        let above = r.minY - size.height - 28, limit = CGFloat(floor) - size.height - 8
        let y = above > topBar.frame.maxY + 4 ? above : r.maxY + 28
        commandBar.frame = CGRect(x: min(view.bounds.width - size.width - 8, max(8, r.midX - size.width / 2)), y: min(limit, max(topBar.frame.maxY + 4, y)), width: size.width, height: size.height)
    }
    var circledFrame: Rect2D? { circled.flatMap { c in document.composed.scene.top(of: c.rid).map { c.frame.offsetBy(Point2D(0, $0)) } } }

    private func restorePlace() {
        let scene = document.composed.scene
        let to = LaunchTarget.restore(restores ?? LaunchState(), scene: scene, zoom: stage.zoom)
        stage.move(to: to.offset, scale: restores == nil ? stage.zoom.scale(.read) : to.scale, animated: false)
        restores = nil
        moved(stage.viewport)
    }

    /// 触っている点が、開いたパネルに隠れないように、紙を上へずらす（§5.1.2）。
    func set(panel next: PanelState) {
        let opens = panelState.height == .folded && next.height != .folded
        panelState = next
        panel.show(next)
        if next.height != .folded { fillPanel() }
        UIView.animate(withDuration: 0.25) { self.view.setNeedsLayout(); self.view.layoutIfNeeded() }
        guard opens, view.bounds.width < view.bounds.height, let p = lastTouch else { return }
        let v = stage.viewport, lift = Chrome.lift(pointY: v.toView(p).y, panelTop: Double(panel.frame.minY))
        if lift > 0 { stage.move(to: Point2D(v.offset.x, v.offset.y + lift / v.scale), animated: true) }
    }
    func open(panel tab: PanelState.Tab, height: PanelState.Height = .middle) {
        var next = panelState
        next.tab = tab
        if next.height == .folded { next.height = height }
        set(panel: next)
    }

    // MARK: 変化を画面に出す

    private func recomposed() {
        for a in session.state.assets { services.images.register(a.sha256, session.assetURL(a.sha256, ext: a.ext)) }
        let composed = document.composed
        canvas.apply(composed.scene, composed.regions.mapValues(\.stage))
        // 選んだものが動いた・消えたら、ボタンの並びも付いていく。
        if !commandBar.isHidden { showCommands() }
        zoomWindow?.refresh()
        minimap.titles = composed.regions.mapValues(\.title)
        minimap.show(composed.scene, stage.viewport.visible)
        topBar.show(canUndo: session.canUndo, canRedo: session.canRedo)
        if panelState.height != .folded { fillPanel() }
        if isSheet { flow.sheetChanged() }
        scheduleViewFiles()
    }

    func apply(_ settings: AppSettings) {
        if canvas.renderer.tone != tone { canvas.renderer = services.renderer(tone) }
        stage.writeScale = settings.writeScale
        if document.composer.showsCost != settings.showsCost { document.composer.showsCost = settings.showsCost }
        showScreen()
        view.setNeedsLayout()
    }

    /// 出来事を状態機械に渡す。
    func send(_ event: ScreenEvent) {
        let next = screen.next(event)
        guard next != screen else { return }
        screen = next
        showScreen()
    }
    var isRecording: Bool { screen == .ask(.recording) }

    private func showScreen() {
        guard isViewLoaded else { return }
        mic.look = isRecording ? .recording : screen == .ask(.sending) ? .sending : isArmed ? .armed : .idle
        transcript.isHidden = !isRecording
        canvas.isReadOnly = !isRecording && (services.settings.isReadOnly || !screen.allowsInk)
        // 全体を見ているときの指のタップは、そこへ寄るのに使う（§5.1）。書くのは Pencil だけにする。
        let fingerWrites = services.settings.allowsFinger && screen != .overview
        if canvas.allowsFingerDrawing != fingerWrites { canvas.allowsFingerDrawing = fingerWrites }
        setTool(tool)
        if let job { jobBar.show(job.kind, job.state) }
        jobBar.isHidden = job == nil
        showCommands()
    }

    func setTool(_ next: ToolState) {
        if next.mode == .eraser, tool.mode != .eraser { toolBeforeEraser = tool.mode }
        tool = next
        var used = next
        if isRecording { used.mode = .pointing }
        canvas.setTool(used)
        zoomWindow?.setTool(used, isReadOnly: canvas.isReadOnly)
        topBar.show(next, isReadOnly: services.settings.isReadOnly)
    }
    /// ユーザーが道具を選んだ。
    func choose(_ next: ToolState) {
        editor.map(finishEditing)
        // 読む幅のままでは書けないので、道具を選んだら紙に戻す。
        if focusView != nil { closeFocus() }
        if next.mode != .lasso { clearSelection() }
        setTool(next)
        send(.tool(next.mode))
    }
    private func editPen(_ n: Int, from source: UIView) {
        guard tool.presets.indices.contains(n) else { return }
        let controller = PenEditor(tool.presets[n]) { [weak self] preset in
            guard let self else { return }
            var t = self.tool
            t.presets[n] = preset; t.mode = .pen; t.preset = n
            self.choose(t)
        }
        let nav = UINavigationController(rootViewController: controller)
        nav.modalPresentationStyle = .popover
        nav.preferredContentSize = CGSize(width: 300, height: 480)
        nav.popoverPresentationController?.sourceView = source
        nav.popoverPresentationController?.sourceRect = source.bounds
        present(nav, animated: true)
    }

    private func showBar() {
        guard (topBar.frame.minY >= 0) != bar.isVisible else { return }
        UIView.animate(withDuration: 0.2) { self.view.setNeedsLayout(); self.view.layoutIfNeeded() }
    }

    private func moved(_ v: StageViewport) {
        minimap.show(document.composed.scene, v.visible)
        send(.zoom(isOverview: stage.zoom.usesSemanticZoom(v.scale)))
        if navigationTarget == nil, let rid = document.composed.scene.region(atY: v.visible.center.y)?.rid, rid != here {
            let old = here
            here = rid
            if old != nil { placeLabel.flash(document.region(rid)?.title ?? "") }
            entered(rid, from: old)
        }
        placeCommands()
        placeChips()
        scheduleSave()
    }

    private func entered(_ rid: String, from old: String?) {
        if isSheet { flow.emit(FlowEvents.entered(rid, from: old, state: session.state)) }
        // 聞いている途中でなければ、「今の章」は見ている所に合わせる。目次の印は、章が同じでも見ている所に付ける。
        if !services.player.isPlaying, let chapter = session.state.region(rid)?.chapterID { select(chapter: chapter) }
        fillPanel()
    }

    // MARK: 動かす

    func go(to rid: String, at point: AppCommand.FocusPoint = .header, animated: Bool = true) {
        let v = stage.viewport, scale = stage.zoom.usesSemanticZoom(v.scale) ? stage.zoom.scale(.read) : v.scale
        guard let to = LaunchTarget.offset(rid: rid, at: point, scene: document.composed.scene, zoom: stage.zoom, scale: scale, visibleHeight: floor) else { return }
        if focusView != nil { closeFocus() }
        isFollowing = false
        let token = UUID()
        navigationTarget = (rid, token)
        stage.move(to: to, scale: scale, animated: animated)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(animated ? 320 : 0))
            guard let self, self.navigationTarget?.token == token else { return }
            self.navigationTarget = nil
            if self.here != rid {
                let old = self.here
                self.here = rid
                self.entered(rid, from: old)
            } else if let chapter = self.session.state.region(rid)?.chapterID {
                self.select(chapter: chapter)
            }
        }
    }
    /// その枠が見える所へ動いて、光らせる。
    func go(to frame: Rect2D, in rid: String) {
        guard let top = document.composed.scene.top(of: rid) else { return }
        if focusView != nil { closeFocus() }
        let v = stage.viewport, scale = max(v.scale, stage.zoom.scale(.read)), h = v.height / scale
        stage.move(to: Point2D(max(0, frame.center.x - v.width / scale / 2), top + frame.y - h * 0.3), scale: scale, animated: true)
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            self?.canvas.flash(frame, in: rid)
        }
    }

    /// 開いた先へ動く。版を読み終えるまでは場所が分からないので、少し待ってから光らせる。
    func land(_ place: Place, animated: Bool = true) {
        guard let rid = place.rid else { return }
        go(to: rid, at: place.at, animated: animated)
        guard let target = place.target else { return }
        Task { [weak self] in
            for _ in 0..<60 {
                guard let self else { return }
                if let frame = self.frame(of: target, in: rid) { return self.go(to: frame, in: rid) }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
    }
    private func frame(of target: String, in rid: String) -> Rect2D? {
        let scene = document.region(rid)?.scene, name = String(target.dropFirst(2))
        return target.hasPrefix("o/") ? UUID(rsString: name).flatMap { scene?.object($0)?.frame } : scene?.block(name)?.frame
    }

    // MARK: 触る

    private func tapped(_ rid: String, _ p: Point2D) {
        let top = document.composed.scene.top(of: rid) ?? 0, sheet = Point2D(p.x, p.y + top), at = stage.viewport.toView(sheet)
        // 上端のタップはバーを戻すだけなので、次に置く場所にはしない。
        let isTopEdge = at.y < Double(view.safeAreaInsets.top + Self.edgeHeight)
        if !isTopEdge { lastTouch = sheet }
        palette?.removeFromSuperview()
        if let editor { return finishEditing(editor) }
        // ズームウィンドウを出している間は、触った所を映す。
        if let zoomWindow { return zoomWindow.aim(at: sheet) }
        // 画面の上端: バーを戻す
        if isTopEdge { bar.tapped(atTop: true); return showBar() }
        if screen == .overview {
            stage.zoom(to: .read, anchor: CGPoint(at))
            return
        }
        if let hit = document.hotspot(rid: rid, at: p, scale: stage.viewport.scale) { return act(hit.action, on: hit.oid, rid) }
        if let pdf, let n = pageIndex(rid), let link = pdf.reader.link(at: p, page: n) {
            switch link {
            case .url(let url): UIApplication.shared.open(url)
            case .page(let to): go(to: PageOps.pdfPage(to))
            }
            return
        }
        if let o = document.composed.scene.region(rid)?.topObject(at: p), !services.settings.isReadOnly {
            // もう選んでいるテキストを触ったら、書き直す。
            if canvas.selection.objectIDs == [o.oid], o.kind == "text" { return edit(o.oid) }
            return canvas.select(Selection(objectIDs: [o.oid]))
        }
        if !canvas.selection.isEmpty || circled != nil { return clearSelection() }
        if isArmed { isArmed = false }
        bar.tapped(atTop: false); showBar()
    }

    private func selected(_ s: Selection) {
        if s.isEmpty { if circled == nil { send(.selectionCleared) } } else { send(.selected) }
        showCommands()
    }
    func clearSelection() {
        circled = nil
        canvas.mark(nil, in: "")
        canvas.select(Selection())
        send(.selectionCleared)
        showCommands()
    }
    func showCommands() {
        let isShown = !isRecording && focusView == nil && (!canvas.selection.isEmpty || circled != nil)
        commandBar.isHidden = !isShown
        if isShown { commandBar.commands = selectionCommands(); placeCommands() }
    }

    func undo() { finishEditingIfNeeded(); clearSelection(); afterUndo(session.undo()) }
    func redo() { finishEditingIfNeeded(); clearSelection(); afterUndo(session.redo()) }
    func jump(to position: Int, in history: UndoHistory) { session.jump(to: position, in: history); afterUndo([]) }
    private func afterUndo(_ ops: [Op]) {
        topBar.show(canUndo: session.canUndo, canRedo: session.canRedo)
        // 型の指名を取り消したら、型も取り下げる（§7.4）。
        let nominations = session.state.nominations, shelf = services.shelf
        if !nominations.isEmpty { Task.detached { try? shelf.follow(nominations) } }
    }
    private func finishEditingIfNeeded() { editor.map(finishEditing) }

    func toast(_ text: String, action: Command? = nil) { toaster.show(text, action: action); view.setNeedsLayout() }

    // MARK: 残す

    /// 今の見え方。
    var launchState: LaunchState {
        var s = LaunchState()
        let v = stage.viewport
        s.sheetID = pdf?.manifest.id ?? session.manifest.sheetID.rsString
        s.bookID = session.manifest.bookID
        s.rid = here
        s.offsetInRegion = v.offset.y - (here.flatMap(document.composed.scene.top) ?? 0)
        s.offsetX = v.offset.x; s.scale = v.scale; s.tool = tool; s.chapterID = chapterID
        return s
    }
    private func scheduleSave() {
        saving?.cancel()
        // 手が 3 秒止まったら、起動用の絵を作り直す（§3.6）。
        saving = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { await self?.saveBootstrap() }
        }
    }
    private func scheduleViewFiles() {
        viewing?.cancel()
        viewing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            if !Task.isCancelled { await self?.writeViewFiles() }
        }
    }

    func saveBootstrap() async {
        guard isLaidOut else { return }
        services.save(launchState)
        guard isSheet, let made = canvas.bootstrap(sheetID: session.manifest.sheetID, watermark: [:]) else { return }
        let store = services.bootstrap(session.manifest.sheetID)
        await Task.detached(priority: .utility) {
            if let png = made.frame.pngData() { try? store.save(png, made.drawing, meta: made.meta) }
        }.value
    }
    /// 今開いているものか。
    func shows(_ place: Place) -> Bool {
        switch place.kind {
        case .sheet(let id): isSheet && session.manifest.sheetID == id
        case .book(let id, _): isSheet && session.manifest.bookID == id
        case .document(let id): pdf?.manifest.id == id
        }
    }
    /// 別のシートに移る。
    func leave() {
        if isMine, services.player.isPlaying { services.player.pause() }
        loadingChapter?.cancel(); idleWatch?.cancel()
        if job != nil { closeJob(isRejected: false) }
        settling?.cancel()
        if zoomWindow != nil { closeZoomWindow() }
        stopCommentary()
        services.memo.onEvent = { _ in }
        flow.stop()
    }
    /// アプリが裏に回る。
    func suspend() async {
        finishEditingIfNeeded()
        if isRecording { cancelRecording() }
        if let thread = threads.close() { flow.close(thread) }
        saving?.cancel(); viewing?.cancel()
        await session.flush()
        await saveBootstrap()
        await writeViewFiles()
    }
    // キーボードと Pencil の操作の中身は SheetViewController+Input.swift
    override var canBecomeFirstResponder: Bool { true }
    override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); _ = becomeFirstResponder() }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) { if !keysBegan(presses) { super.pressesBegan(presses, with: event) } }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) { if !keysEnded(presses) { super.pressesEnded(presses, with: event) } }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) { if !keysEnded(presses) { super.pressesCancelled(presses, with: event) } }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        canvas.releaseMemory()
        services.releaseMemory()
    }
}
