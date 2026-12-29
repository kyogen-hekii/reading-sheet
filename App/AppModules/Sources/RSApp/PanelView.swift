import RKListen
import RSAppCore
import RSCanvas
import RSObjects
import RSObjectsCore
import RSSpeechCore
import UIKit

/// 下のパネル（画面C）。畳むと 36pt の取っ手だけになり、ミニプレーヤーを兼ねる。横持ちでは左に置く。
final class PanelView: UIView {
    /// 高さかタブを変えた
    var onState: (PanelState) -> Void = { _ in }
    var onLap: () -> Void = {}, onToggle: () -> Void = {}, onPick: () -> Void = {}
    private(set) var state = PanelState()

    let listen = ListenTab(), figures = FigureTray(), text = ChapterTextView()
    let contents = RowListView(), picks = RowListView(), patterns = RowListView()

    private let back = overlayBackground(radius: 12), grip = UIView(), handle = UIView()
    private lazy var lap = UIButton.text("") { [weak self] in self?.onLap() }
    private lazy var play = UIButton.symbol("play.fill", "再生") { [weak self] in self?.onToggle() }
    private let chapter = UILabel()
    private lazy var pick = UIButton.text("拾う") { [weak self] in self?.onPick() }
    private let tabs = UISegmentedControl(items: PanelState.Tab.allCases.map(\.title))
    private var pages: [(PanelState.Tab, UIView)] { [(.listen, listen), (.figures, figures), (.text, text), (.contents, contents), (.picks, picks), (.patterns, patterns)] }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(back); addSubview(handle)
        grip.backgroundColor = .systemGray4; grip.layer.cornerRadius = 2; grip.isUserInteractionEnabled = false
        chapter.font = .preferredFont(forTextStyle: .footnote); chapter.textColor = .secondaryLabel
        lap.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var a = $0; a.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium); return a }
        for v in [grip, lap, play, chapter, pick] { handle.addSubview(v) }
        addSubview(tabs)
        for (_, v) in pages { v.isHidden = true; addSubview(v) }
        contents.emptyText = "章がまだありません"; picks.emptyText = "この章の拾いと問答は、ここに並びます"; patterns.emptyText = "型がまだありません"
        tabs.addAction(UIAction { [weak self] _ in
            guard let self, PanelState.Tab.allCases.indices.contains(self.tabs.selectedSegmentIndex) else { return }
            self.change { $0.tab = PanelState.Tab.allCases[self.tabs.selectedSegmentIndex] }
        }, for: .valueChanged)

        let tap = UITapGestureRecognizer(), pan = UIPanGestureRecognizer()
        tap.onFire { [weak self] g in if g.state == .ended { self?.change { $0.height = $0.height == .folded ? .middle : .folded } } }
        pan.onFire { [weak self] g in
            guard let self, let g = g as? UIPanGestureRecognizer, g.state == .ended else { return }
            let to = self.state.height(draggedBy: Double(g.translation(in: self).y), velocity: Double(g.velocity(in: self).y))
            self.change { $0.height = to }
        }
        for g in [tap, pan] { handle.addGestureRecognizer(g) }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    private func change(_ edit: (inout PanelState) -> Void) {
        var next = state
        edit(&next)
        if next != state { onState(next) }
    }
    func show(_ next: PanelState) {
        state = next
        tabs.selectedSegmentIndex = PanelState.Tab.allCases.firstIndex(of: next.tab) ?? 0
        let isOpen = next.height != .folded
        tabs.isHidden = !isOpen
        for (tab, v) in pages { v.isHidden = !isOpen || tab != next.tab }
        setNeedsLayout()
    }
    func show(chapter title: String, isPlaying: Bool, canPlay: Bool, progress: Double?) {
        chapter.text = progress.map { "\(title)　用意しています \(Int($0 * 100))%" } ?? title
        play.setSymbol(isPlaying ? "pause.fill" : "play.fill")
        play.accessibilityLabel = isPlaying ? "一時停止" : "再生"
        play.isEnabled = canPlay; pick.isEnabled = canPlay
    }
    func show(lap text: String) { lap.configuration?.title = text; setNeedsLayout() }

    override func layoutSubviews() {
        super.layoutSubviews()
        back.frame = bounds
        // 見た目は 36pt。触れる範囲は、取っ手の全体とボタンの上下で 44pt に近づける。
        let h = CGFloat(Chrome.handleHeight), w = bounds.width
        handle.frame = CGRect(x: 0, y: 0, width: w, height: h)
        grip.frame = CGRect(x: w / 2 - 18, y: 3, width: 36, height: 4)
        let badge = min(150, lap.sizeThatFits(bounds.size).width)
        lap.frame = CGRect(x: 4, y: 0, width: badge, height: h)
        pick.frame = CGRect(x: w - 72, y: 0, width: 68, height: h)
        play.frame = CGRect(x: lap.frame.maxX, y: 0, width: 44, height: h)
        chapter.frame = CGRect(x: play.frame.maxX, y: 4, width: max(0, pick.frame.minX - play.frame.maxX), height: h - 4)
        tabs.frame = CGRect(x: 12, y: h + 2, width: w - 24, height: 32)
        let body = CGRect(x: 0, y: h + 40, width: w, height: max(0, bounds.height - h - 40 - safeAreaInsets.bottom))
        for (_, v) in pages where v.frame != body { v.frame = body }
    }
    /// 取っ手のボタンの上下を広げる。
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if point.y >= -8, point.y <= CGFloat(Chrome.handleHeight) {
            for b in [lap, play, pick] where b.isEnabled && !b.isHidden && b.frame.insetBy(dx: 0, dy: -8).contains(point) { return b }
        }
        return super.hitTest(point, with: event)
    }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: 0, dy: -8).contains(point) }
}

/// 「聞く」。位置・速さ・前後の区間と、今読んでいる文。
final class ListenTab: UIView {
    var onSeek: (Double) -> Void = { _ in }, onStep: (Bool) -> Void = { _ in }, onSkip: (Double) -> Void = { _ in }, onToggle: () -> Void = {}
    var rateMenu: @MainActor () -> [Command] = { [] }
    /// 本が無いときの案内
    var emptyText = "" { didSet { line.text = emptyText } }
    private let slider = UISlider(), now = UILabel(), left = UILabel(), line = UILabel()
    private var isDragging = false
    private lazy var play = UIButton.symbol("play.fill", "再生", size: 30) { [weak self] in self?.onToggle() }
    private lazy var controls = [
        UIButton.symbol("backward.end", "前の文") { [weak self] in self?.onStep(false) }, UIButton.symbol("gobackward.15", "15 秒戻る", size: 22) { [weak self] in self?.onSkip(-15) },
        play, UIButton.symbol("goforward.15", "15 秒進む", size: 22) { [weak self] in self?.onSkip(15) }, UIButton.symbol("forward.end", "次の文") { [weak self] in self?.onStep(true) },
    ]
    private lazy var rate = UIButton.text("1.0×")

    override init(frame: CGRect) {
        super.init(frame: frame)
        for l in [now, left] { l.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular); l.textColor = .secondaryLabel }
        left.textAlignment = .right
        line.numberOfLines = 0; line.font = .preferredFont(forTextStyle: .title3)
        slider.addAction(UIAction { [weak self] _ in self?.isDragging = true }, for: .valueChanged)
        slider.addAction(UIAction { [weak self] _ in if let self { self.isDragging = false; self.onSeek(Double(self.slider.value)) } }, for: [.touchUpInside, .touchUpOutside])
        rate.setMenu(isPrimary: true) { [weak self] in self?.rateMenu() ?? [] }
        for v in [slider, now, left, line, rate] + controls { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    func show(_ model: PlayerModel, rate speed: Double, text: String?, canPlay: Bool) {
        play.setSymbol(model.state == .playing ? "pause.fill" : "play.fill", size: 30)
        for c in controls { c.isEnabled = canPlay }
        slider.isEnabled = canPlay
        slider.maximumValue = Float(max(1, model.duration))
        if !isDragging { slider.value = Float(model.time) }
        now.text = clock(model.time); left.text = "-" + clock(model.duration - model.time)
        rate.configuration?.title = String(format: "%.2g×", speed)
        line.text = canPlay ? text ?? "" : emptyText
        line.textColor = canPlay ? .label : .secondaryLabel
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        slider.frame = CGRect(x: 20, y: 6, width: w - 40, height: 32)
        now.frame = CGRect(x: 20, y: 38, width: 80, height: 16); left.frame = CGRect(x: w - 100, y: 38, width: 80, height: 16)
        let step = min(64, (w - 40) / 5), x = w / 2 - step * 2.5
        for (n, c) in controls.enumerated() { c.frame = CGRect(x: x + step * CGFloat(n), y: 56, width: step, height: 52) }
        rate.frame = CGRect(x: w - 76, y: 62, width: 64, height: 40)
        line.frame = CGRect(x: 24, y: 116, width: w - 48, height: max(0, bounds.height - 124))
    }
}

/// 図トレイ。タップで拾い、ドラッグでシートに置く。
final class FigureTray: UIView, UIDragInteractionDelegate {
    var onTap: (BookFigure) -> Void = { _ in }
    var menu: @MainActor (BookFigure) -> [Command] = { _ in [] }
    private let scroll = UIScrollView(), empty = UILabel()
    private var tiles: [(figure: BookFigure, view: UIButton)] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        empty.text = "この章の図は、ここに並びます"; empty.textColor = .secondaryLabel; empty.textAlignment = .center; empty.font = .preferredFont(forTextStyle: .subheadline)
        for v in [scroll, empty] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    func show(_ figures: [BookFigure]) {
        guard figures != tiles.map(\.figure) else { return }
        for t in tiles { t.view.removeFromSuperview() }
        tiles = figures.map { f in
            var c = UIButton.Configuration.plain()
            c.title = f.caption; c.imagePlacement = .top; c.imagePadding = 4; c.titleLineBreakMode = .byTruncatingTail
            c.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var a = $0; a.font = .systemFont(ofSize: 11); return a }
            let b = UIButton(configuration: c, primaryAction: UIAction { [weak self] _ in self?.onTap(f) })
            b.tintColor = .label
            b.accessibilityLabel = f.caption.isEmpty ? "図" : f.caption
            b.setMenu(isPrimary: false) { [weak self] in self?.menu(f) ?? [] }
            let drag = UIDragInteraction(delegate: self)
            drag.isEnabled = true
            b.addInteraction(drag)
            Task { [weak b] in
                let image = await Task.detached { PictureFile.decode(f.image, maxPixels: 480) }.value
                if let image { b?.configuration?.image = UIImage(cgImage: image, scale: 3, orientation: .up) }
            }
            scroll.addSubview(b)
            return (f, b)
        }
        empty.isHidden = !figures.isEmpty
        setNeedsLayout()
    }
    /// 図キュー: 先頭に出して、軽く光らせる（§5.5）。
    func bring(_ id: String) {
        guard let i = tiles.firstIndex(where: { $0.figure.id == id }) else { return }
        tiles.insert(tiles.remove(at: i), at: 0)
        let view = tiles[0].view
        UIView.animate(withDuration: 0.25) { self.setNeedsLayout(); self.layoutIfNeeded() }
        scroll.setContentOffset(.zero, animated: true)
        view.backgroundColor = UIColor.systemYellow.withAlphaComponent(0.4)
        UIView.animate(withDuration: 1.2) { view.backgroundColor = .clear }
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds; empty.frame = bounds
        let columns = max(2, Int(bounds.width / 180)), w = (bounds.width - 16) / CGFloat(columns), h = w * 0.85
        for (n, t) in tiles.enumerated() { t.view.frame = CGRect(x: 8 + w * CGFloat(n % columns), y: h * CGFloat(n / columns), width: w - 4, height: h - 4) }
        scroll.contentSize = CGSize(width: bounds.width, height: h * CGFloat((tiles.count + columns - 1) / columns))
    }

    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
        guard let f = tiles.first(where: { $0.view === interaction.view })?.figure, let provider = NSItemProvider(contentsOf: f.image) else { return [] }
        let item = UIDragItem(itemProvider: provider)
        // 自分のシートに落としたときは、出典ごと受け取る。
        item.localObject = f
        return [item]
    }
}

/// 章の本文。再生に合わせて今のブロックを強調し、選んだ語を拾ったり、問うたりできる。
final class ChapterTextView: UIView, UITextViewDelegate {
    /// 選んだ語と、そのブロック
    var onPick: (PickDraft.Kind, SpeechSegment.Key, String) -> Void = { _, _, _ in }
    var onAsk: (SpeechSegment.Key, String) -> Void = { _, _ in }
    var onPlay: (SpeechSegment.Key) -> Void = { _ in }
    private let view = UITextView(), empty = UILabel()
    private(set) var text = ChapterText([])
    private var current: SpeechSegment.Key?
    /// 自分でスクロールしたら、少しの間は追わない
    private var followsAgainAt = Date.distantPast

    override init(frame: CGRect) {
        super.init(frame: frame)
        view.isEditable = false; view.backgroundColor = .clear; view.delegate = self
        view.textContainerInset = UIEdgeInsets(top: 8, left: 16, bottom: 40, right: 16)
        empty.text = "章の本文は、ここに出ます"; empty.textColor = .secondaryLabel; empty.textAlignment = .center; empty.font = .preferredFont(forTextStyle: .subheadline)
        for v in [view, empty] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    override func layoutSubviews() { super.layoutSubviews(); view.frame = bounds; empty.frame = bounds }

    func show(_ blocks: [SpeechBlock]) {
        let next = ChapterText(blocks)
        guard next != text else { return }
        text = next; current = nil
        empty.isHidden = !next.string.isEmpty
        let body = NSMutableAttributedString(string: next.string, attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label, .paragraphStyle: Self.paragraph])
        for p in next.pieces where p.isHeading { body.addAttribute(.font, value: UIFont.preferredFont(forTextStyle: .headline), range: NSRange(p.range)) }
        view.attributedText = body
        view.contentOffset = .zero
    }
    private static let paragraph: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 5; p.paragraphSpacing = 8
        return p
    }()

    func follow(_ key: SpeechSegment.Key?) {
        guard key != current else { return }
        if let old = current.flatMap(text.range) { view.textStorage.removeAttribute(.backgroundColor, range: NSRange(old)) }
        current = key
        guard let range = key.flatMap(text.range) else { return }
        view.textStorage.addAttribute(.backgroundColor, value: UIColor.systemYellow.withAlphaComponent(0.35), range: NSRange(range))
        if !isHidden, Date() > followsAgainAt, view.selectedRange.length == 0 { view.scrollRangeToVisible(NSRange(range)) }
    }
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { followsAgainAt = Date(timeIntervalSinceNow: 8) }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard let from = Range(range), let word = text.selection(from) else { return UIMenu(children: suggestedActions) }
        return UIMenu(children: [
            Command("用語として拾う", "tag") { [weak self] in self?.onPick(.term, word.key, word.text) },
            Command("文を拾う", "text.quote") { [weak self] in self?.onPick(.passage, word.key, word.text) },
            Command("問う", "mic") { [weak self] in self?.onAsk(word.key, word.text) },
            Command("ここから聞く", "play") { [weak self] in self?.onPlay(word.key) },
        ].map(\.element) + suggestedActions)
    }
}
