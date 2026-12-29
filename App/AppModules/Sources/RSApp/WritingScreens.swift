import RSAppCore
import RSAppLink
import RSCanvas
import RSCanvasCore
import RSFormat
import RSObjects
import RSObjectsCore
import UIKit

/// undo の履歴のつまみ（§5.9 の「深い undo」）。動かしている間は名前だけを見せ、離したときに一気に戻す。
final class HistoryBar: UIView {
    var onPick: (Int) -> Void = { _ in }, onClose: () -> Void = {}
    private let history: UndoHistory
    private let back = overlayBackground(radius: 14), slider = UISlider(), label = UILabel(), when = UILabel()
    private lazy var close = UIButton.symbol("xmark", "閉じる") { [weak self] in self?.onClose() }

    init(_ history: UndoHistory) {
        self.history = history
        super.init(frame: .zero)
        slider.maximumValue = Float(max(1, history.steps.count)); slider.value = Float(history.position)
        label.font = .preferredFont(forTextStyle: .subheadline)
        when.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); when.textColor = .secondaryLabel; when.textAlignment = .right
        slider.addAction(UIAction { [weak self] _ in self?.show() }, for: .valueChanged)
        slider.addAction(UIAction { [weak self] _ in if let self { self.slider.value = Float(self.index); self.onPick(self.index) } }, for: [.touchUpInside, .touchUpOutside])
        for v in [back, slider, label, when, close] { addSubview(v) }
        show()
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    private var index: Int { min(history.steps.count, max(0, Int(slider.value.rounded()))) }
    private func show() {
        let n = index
        label.text = "\(n) / \(history.steps.count)　\(history.label(at: n))"
        when.text = n > 0 ? history.steps[n - 1].at?.formatted(date: .omitted, time: .shortened) : nil
        slider.accessibilityValue = label.text
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        back.frame = bounds
        close.frame = CGRect(x: bounds.width - 48, y: 0, width: 44, height: 40)
        label.frame = CGRect(x: 16, y: 6, width: bounds.width - 150, height: 28)
        when.frame = CGRect(x: bounds.width - 130, y: 6, width: 78, height: 28)
        slider.frame = CGRect(x: 16, y: 38, width: bounds.width - 32, height: 34)
    }
}

extension SheetViewController {
    // MARK: undo の履歴

    func openHistoryBar() {
        historyBar?.removeFromSuperview()
        let history = session.history(limit: 200)
        guard !history.steps.isEmpty else { return toast("戻せるものが、まだありません") }
        editor.map(finishEditing)
        clearSelection()
        let made = HistoryBar(history)
        made.onClose = { [weak self] in self?.closeHistoryBar() }
        made.onPick = { [weak self] to in
            guard let self else { return }
            // 開いている間に書き足していたら、古い並びでは動かさない。
            guard self.session.history(limit: 200) == history else { self.toast("書き足したので、履歴を開き直します"); return self.openHistoryBar() }
            self.jump(to: to, in: history)
            self.openHistoryBar()
        }
        view.addSubview(made)
        historyBar = made
        view.setNeedsLayout()
    }
    func closeHistoryBar() { historyBar?.removeFromSuperview(); historyBar = nil }

    // MARK: ズームウィンドウ

    func toggleZoomWindow() {
        if zoomWindow != nil { return closeZoomWindow() }
        guard !services.settings.isReadOnly, !session.state.isReadOnly else { return }
        if focusView != nil { closeFocus() }
        // 書くズームのおよそ 2 倍に映す。
        let made = ZoomWindowView(canvas, at: insertionPoint, scale: stage.zoom.scale(.write) * 1.8)
        made.onClose = { [weak self] in self?.closeZoomWindow() }
        made.onAim = { [weak self] target in self?.keepInSight(target) }
        view.insertSubview(made, belowSubview: transcript)
        zoomWindow = made
        if tool.inking == nil { var t = tool; t.mode = .pen; choose(t) } else { setTool(tool) }
        view.setNeedsLayout()
    }
    func closeZoomWindow() {
        zoomWindow?.end(); zoomWindow?.removeFromSuperview()
        zoomWindow = nil
        view.setNeedsLayout()
    }
    /// 映している所が、帯の下に隠れないように紙を送る。
    private func keepInSight(_ target: Rect2D) {
        guard let zoomWindow else { return }
        let v = stage.viewport, bottom = v.offset.y + Double(zoomWindow.frame.minY) / v.scale - 12, top = v.offset.y + Double(topBar.frame.maxY) / v.scale
        if target.maxY > bottom { stage.move(to: Point2D(v.offset.x, v.offset.y + target.maxY - bottom), animated: true) } else if target.y < top { stage.move(to: Point2D(v.offset.x, max(0, v.offset.y - (top - target.y))), animated: true) }
    }

    // MARK: 手書きのテキスト化

    func convertToText(_ s: Selection) {
        let strokes = canvas.strokes(of: s.strokeIDs), sids = s.strokeIDs
        let picture = document.bounds(of: Selection(strokeIDs: sids)).map { canvas.picture(of: $0.insetBy(-8), scale: 3) }
        toast("手書きを読んでいます")
        Task { [weak self] in
            var text: String?
            // 日本語を読めない認識器に渡すと、でたらめな英字になる。そのときは LLM に回す（S4）。
            if Handwriting.readsJapanese { text = await Handwriting.text(strokes) }
            if text == nil, let assistant = self?.services.assistant, let png = picture?.pngData() {
                do { text = try await assistant.transcribe(png) } catch { self?.toast(Assistant.describe(error)); return }
            }
            guard let self else { return }
            guard let text, !text.isEmpty else { return self.toast("読み取れませんでした") }
            // 読んでいる間に消した・動かした線は、置き換えない。
            guard sids.allSatisfy({ sid in self.session.state.strokes.contains { $0.sid == sid } }), let oid = self.document.replace(sids, with: text) else { return self.toast("手書きが変わったので、やめました") }
            self.canvas.select(Selection(objectIDs: [oid]))
            self.toast("テキストにしました", action: Command("手書きに戻す") { [weak self] in self?.undo() })
        }
    }

    // MARK: 要素（クリップ棚）

    func keepAsElement(_ s: Selection) {
        guard let clip = document.copy(s), let box = document.bounds(of: s) else { return }
        let picture = canvas.picture(of: box.insetBy(-4), scale: 2).pngData()
        ask("要素に残す", message: "＋ の「要素」から、どのシートにも置けます", placeholder: "名前", done: "残す") { [weak self] name in
            guard let self else { return }
            let files = Dictionary(uniqueKeysWithValues: clip.assets.compactMap { sha in self.services.assetURL(sha).map { (sha, $0) } })
            // 絵の実体が無いまま残すと、貼ったときに空枠になる。
            guard files.count == clip.assets.count else { return self.toast("絵がまだ届いていないので、残せませんでした") }
            guard let shelf = self.services.elements else { return self.toast("保存場所に届かないので、残せませんでした") }
            do { try shelf.save(clip, name: name.isEmpty ? "要素" : name, picture: picture, assets: files); self.toast("要素に残しました") } catch { self.toast("要素を保存できませんでした") }
        }
    }
    func openElements() {
        guard let shelf = services.elements else { return toast("保存場所に届かないので、要素を開けません") }
        let at = insertionPoint
        let list = ListController(title: "要素")
        list.list.emptyText = "投げ縄で選んで「要素に残す」を押すと、ここに並びます"
        list.make = { [weak self, weak list] in
            [RowSection(footer: "左へスワイプで削除、長押しで名前を変える", shelf.list().map { e in
                Row(e.name, String(e.createdAt.prefix(10)), symbol: "square.on.circle") {
                    self?.dismiss(animated: true)
                    guard let clip = try? shelf.load(e.id) else { self?.toast("この要素を読めませんでした"); return }
                    self?.place(clip, at: at) { shelf.asset($0, of: e.id) }
                }.with {
                    $0.picture = { UIImage(contentsOfFile: shelf.picture(of: e.id).path) }
                    $0.swipe = [Command("削除", isDestructive: true) { try? shelf.delete(e.id); list?.reload() }]
                    $0.menu = { [Command("名前を変える", "pencil") { list?.ask("名前", text: e.name) { name in if !name.isEmpty { try? shelf.rename(e.id, name); list?.reload() } } }] }
                }
            })].filter { !$0.rows.isEmpty }
        }
        presentSheet(list)
    }

    // MARK: 録音と線

    /// 録音メモを流す。そのとき書いた線が、流れに合わせて光る。
    func play(recording object: SheetObject, from time: Double? = nil) {
        guard let sha = object.asset, let url = session.assetURL(sha) else { return }
        let file = services.memo
        stopCommentary()
        if file.isPlaying, time == nil { file.pause(); return canvas.light([]) }
        services.player.pause()
        let ink = RecordingInk(object, strokes: session.state.strokes.map(\.sid)) { session.ink($0) }
        file.onEvent = { [weak self] event in
            switch event {
            case .time(let t): self?.canvas.light(ink?.lit(at: t) ?? [])
            case .finished, .interrupted, .failed: self?.canvas.light([])
            case .resumable: break
            }
        }
        do {
            try file.load(url)
            if let time { file.seek(to: time) }
            try file.play()
        } catch { toast("音声を開けませんでした") }
    }
    /// 選んだ線を書いていたときの録音。
    func recording(behind sid: UUID) -> (object: SheetObject, time: Double)? {
        for object in session.state.objects where object.objectKind == .audio {
            if let t = RecordingInk(object, strokes: [sid], record: { session.ink($0) })?.time(of: sid) { return (object, t) }
        }
        return nil
    }
}
