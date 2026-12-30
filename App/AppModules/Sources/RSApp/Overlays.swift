import RSAppCore
import RSCanvasCore
import RSFormat
import UIKit

/// マイク（48pt の円。§5.1.2）。押すと録音、もう一度押すと確定。ドラッグで動かせ、長押しで問い方を選べる。
final class MicButton: UIView {
    enum Look: Equatable { case idle, armed, recording, sending }
    var onTap: () -> Void = {}, onHold: () -> Void = {}
    /// 動かし終えた。親の座標での中心
    var onMove: (CGPoint) -> Void = { _ in }
    var look = Look.idle { didSet { if look != oldValue { redraw() } } }
    /// 声の大きさ（0〜1）
    var level = 0.0 { didSet { ring.transform = CGAffineTransform(scaleX: 1 + 0.5 * level, y: 1 + 0.5 * level) } }
    private let circle = UIView(), ring = UIView(), icon = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        for v in [ring, circle, icon] { v.isUserInteractionEnabled = false; addSubview(v) }
        icon.contentMode = .center
        circle.layer.shadowOpacity = 0.2; circle.layer.shadowRadius = 4; circle.layer.shadowOffset = CGSize(width: 0, height: 1)
        ring.backgroundColor = UIColor.systemRed.withAlphaComponent(0.25)
        isAccessibilityElement = true; accessibilityLabel = "問う"; accessibilityTraits = .button
        let tap = UITapGestureRecognizer(), hold = UILongPressGestureRecognizer(), pan = UIPanGestureRecognizer()
        tap.onFire { [weak self] g in if g.state == .ended { self?.onTap() } }
        hold.onFire { [weak self] g in if g.state == .began { self?.onHold() } }
        pan.onFire { [weak self] g in if let g = g as? UIPanGestureRecognizer { self?.dragged(g) } }
        for g in [tap, hold, pan] { addGestureRecognizer(g) }
        redraw()
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    override func accessibilityActivate() -> Bool { onTap(); return true }

    override func layoutSubviews() {
        super.layoutSubviews()
        for v in [ring, circle, icon] { v.bounds = bounds; v.center = CGPoint(x: bounds.midX, y: bounds.midY) }
        ring.layer.cornerRadius = bounds.width / 2; circle.layer.cornerRadius = bounds.width / 2
    }
    private func redraw() {
        let isOn = look == .recording
        circle.backgroundColor = isOn ? .systemRed : look == .armed ? .systemBlue : .secondarySystemBackground
        icon.image = UIImage(systemName: isOn ? "stop.fill" : look == .sending ? "ellipsis" : "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 20))
        icon.tintColor = look == .idle || look == .sending ? .label : .white
        ring.isHidden = !isOn
        accessibilityValue = isOn ? "録音中" : nil
        if !isOn { level = 0 }
    }
    private func dragged(_ g: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        let d = g.translation(in: parent)
        center = CGPoint(x: center.x + d.x, y: center.y + d.y)
        g.setTranslation(.zero, in: parent)
        if g.state == .ended { onMove(center) }
    }
}

/// 録音中に出す、途中の書き起こし。
final class TranscriptView: UIView {
    static let askHint = "話してください。指でタップした所が、指さしになります"
    var onCancel: () -> Void = {}
    /// まだ何も聞き取っていない間に出す文
    var hint = TranscriptView.askHint
    private let back = overlayBackground(radius: 12), label = UILabel()
    private lazy var cancel = UIButton.symbol("xmark.circle.fill", "やめる", size: 20) { [weak self] in self?.onCancel() }
    override init(frame: CGRect) {
        super.init(frame: frame)
        label.numberOfLines = 3; label.font = .preferredFont(forTextStyle: .body)
        for v in [back, label, cancel] { addSubview(v) }
        show("")
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    func show(_ text: String) {
        label.text = text.isEmpty ? hint : text
        label.textColor = text.isEmpty ? .secondaryLabel : .label
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        back.frame = bounds
        label.frame = CGRect(x: 14, y: 6, width: bounds.width - 14 - 48, height: bounds.height - 12)
        cancel.frame = CGRect(x: bounds.width - 46, y: (bounds.height - 44) / 2, width: 44, height: 44)
    }
}

/// 右端のミニマップ（10pt。触ると 56pt に広がって、章の名前が出る）。
final class MinimapView: UIView {
    /// なぞった所（シートの座標の y）
    var onScrub: (Double) -> Void = { _ in }
    var onPick: (String) -> Void = { _ in }
    var titles: [String: String] = [:]
    private var scene = SheetScene(), viewport = Rect2D(0, 0, 0, 0)
    private(set) var isExpanded = false
    private var folding: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear; isOpaque = false; contentMode = .redraw
        accessibilityLabel = "ミニマップ"
        let tap = UITapGestureRecognizer(), pan = UIPanGestureRecognizer()
        tap.onFire { [weak self] g in if let self, g.state == .ended { self.touched(g.location(in: self), isTap: true) } }
        pan.onFire { [weak self] g in if let self { self.touched(g.location(in: self), isTap: false) } }
        for g in [tap, pan] { addGestureRecognizer(g) }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    private var model: MinimapModel { MinimapModel(scene: scene, viewport: viewport, height: Double(bounds.height)) }
    func show(_ scene: SheetScene, _ viewport: Rect2D) {
        guard scene != self.scene || viewport != self.viewport else { return }
        self.scene = scene; self.viewport = viewport
        setNeedsDisplay()
    }
    /// 見えるのは 10pt でも、触れる範囲は 24pt まで広げる（右端の余白だけで、紙の中には食い込ませない）。
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: -14, dy: 0).contains(point) }

    private func touched(_ p: CGPoint, isTap: Bool) {
        // 1 回目のタップで広げ、広がっていれば、その章へ飛ぶ。
        if isTap, isExpanded { if let rid = model.region(at: Double(p.y)) { onPick(rid) } } else if !isTap { onScrub(model.sheetY(at: Double(p.y))) }
        expand(true)
        folding?.cancel()
        folding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.expand(false) }
        }
    }
    private func expand(_ on: Bool) {
        guard isExpanded != on else { return }
        isExpanded = on
        superview?.setNeedsLayout()
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let m = model
        if isExpanded { ctx.setFillColor(UIColor.systemBackground.withAlphaComponent(0.92).cgColor); ctx.fill(bounds) }
        for (n, mark) in m.marks.enumerated() {
            ctx.setFillColor((n % 2 == 0 ? UIColor.systemGray4 : UIColor.systemGray5).cgColor)
            ctx.fill(CGRect(x: bounds.width - 6, y: mark.y, width: 4, height: max(1, mark.height - 1)))
            if isExpanded, mark.height > 10, let title = titles[mark.rid] {
                NSAttributedString(string: title, attributes: [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: UIColor.label])
                    .draw(in: CGRect(x: 3, y: mark.y + 1, width: Double(bounds.width) - 12, height: min(24, mark.height - 1)))
            }
        }
        ctx.setFillColor(UIColor.systemBlue.withAlphaComponent(0.45).cgColor)
        ctx.fill(CGRect(x: bounds.width - 8, y: m.window.y, width: 8, height: max(6, m.window.height)))
    }
}

/// 下に少しの間だけ出る知らせ。操作を 1 つ付けられる（「取り消す」など）。
final class Toaster: UIView {
    private let back = overlayBackground(radius: 18), label = UILabel()
    private var button: UIButton?
    private var hiding: Task<Void, Never>?
    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .preferredFont(forTextStyle: .subheadline)
        for v in [back, label] { addSubview(v) }
        isHidden = true
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    func show(_ text: String, seconds: Double = 4, action: Command? = nil) {
        label.text = text
        button?.removeFromSuperview()
        button = action.map { a in UIButton.text(a.title) { [weak self] in self?.isHidden = true; a.action() } }
        if let button { addSubview(button) }
        isHidden = false; alpha = 1
        UIAccessibility.post(notification: .announcement, argument: text)
        superview?.setNeedsLayout()
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            UIView.animate(withDuration: 0.3) { self.alpha = 0 } completion: { [weak self] _ in if self?.alpha == 0 { self?.isHidden = true } }
        }
    }
    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let b = button?.sizeThatFits(size).width ?? 0, w = label.sizeThatFits(size).width
        return CGSize(width: min(size.width, w + b + 32), height: 44)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        back.frame = bounds
        let b = button?.sizeThatFits(bounds.size).width ?? 0
        label.frame = CGRect(x: 16, y: 0, width: bounds.width - 32 - b, height: bounds.height)
        button?.frame = CGRect(x: bounds.width - b - 8, y: 0, width: b, height: bounds.height)
    }
}

/// 選んだものの操作バー。並びきらない分は、最後の「⋯」に入れる。
final class CommandBar: UIView {
    private let back = overlayBackground(radius: 12)
    private var buttons: [UIButton] = []
    var commands: [Command] = [] { didSet { rebuild() } }
    override init(frame: CGRect) { super.init(frame: frame); addSubview(back) }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    private func rebuild() {
        for b in buttons { b.removeFromSuperview() }
        buttons = commands.map { c in
            let b = UIButton.symbol(c.symbol ?? "ellipsis", c.title) { c.action() }
            b.configuration?.title = c.title
            b.configuration?.imagePlacement = .top
            b.configuration?.imagePadding = 1
            b.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { var a = $0; a.font = .systemFont(ofSize: 10); return a }
            b.tintColor = c.isDestructive ? .systemRed : .label
            b.isEnabled = c.isEnabled
            if !c.children.isEmpty { b.setMenu(isPrimary: true) { c.children } }
            addSubview(b)
            return b
        }
        setNeedsLayout()
    }
    static let cell = CGSize(width: 56, height: 48)
    override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: min(size.width, Self.cell.width * CGFloat(buttons.count)), height: Self.cell.height) }
    override func layoutSubviews() {
        super.layoutSubviews()
        back.frame = bounds
        let w = bounds.width / CGFloat(max(1, buttons.count))
        for (n, b) in buttons.enumerated() { b.frame = CGRect(x: w * CGFloat(n), y: 0, width: w, height: bounds.height) }
    }
}

/// 清書などの進みと、失敗したときの操作（画面B の Job.*）。
final class JobBar: UIView {
    var onRun: () -> Void = {}, onClose: () -> Void = {}
    private let back = overlayBackground(radius: 12), label = UILabel(), bar = UIProgressView(progressViewStyle: .default)
    private lazy var run = UIButton.text("実行", isFilled: true) { [weak self] in self?.onRun() }
    private lazy var close = UIButton.text("やめる") { [weak self] in self?.onClose() }
    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = .preferredFont(forTextStyle: .subheadline); label.numberOfLines = 2
        for v in [back, label, bar, run, close] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    func show(_ kind: SheetScreen.JobKind, _ job: SheetScreen.Job) {
        let name = switch kind { case .typeset: "清書"; case .akapen: "赤ペンの反映"; case .pattern: "型の適用" }
        bar.isHidden = true; run.isHidden = true
        switch job {
        case .preparing: label.text = "\(name)の用意をしています"
        case .confirm(let usd): label.text = String(format: "%@は、今日の予算を超えます（見込み $%.2f）", name, usd); run.isHidden = false; run.configuration?.title = "実行"
        case .running(let p): label.text = "\(name)をしています"; bar.isHidden = false; bar.progress = Float(p)
        case .preview: label.text = "\(name)ができました"; run.isHidden = false; run.configuration?.title = "見る"
        case .error(let why): label.text = why; run.isHidden = false; run.configuration?.title = "もう一度"
        }
        setNeedsLayout()
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        back.frame = bounds
        close.frame = CGRect(x: bounds.width - 76, y: 0, width: 72, height: bounds.height)
        run.frame = CGRect(x: close.frame.minX - 84, y: 8, width: 80, height: bounds.height - 16)
        let to = run.isHidden ? close.frame.minX : run.frame.minX
        label.frame = CGRect(x: 14, y: 4, width: to - 20, height: bounds.height - 12)
        bar.frame = CGRect(x: 14, y: bounds.height - 8, width: to - 20, height: 4)
    }
}

/// ペン先に出るパレット（Pencil Pro のスクイーズ。§5.1.2）: ペン 5・消しゴム・投げ縄・マイク・undo。
final class RadialPalette: UIView {
    struct Item {
        var symbol: String, label: String, color: UIColor?
        var action: @MainActor () -> Void
        init(_ symbol: String, _ label: String, _ color: UIColor? = nil, action: @escaping @MainActor () -> Void) { self.symbol = symbol; self.label = label; self.color = color; self.action = action }
    }
    static let radius: CGFloat = 76
    init(_ items: [Item], at center: CGPoint, in bounds: CGRect) {
        let side = Self.radius * 2 + 48
        super.init(frame: CGRect(x: 0, y: 0, width: side, height: side))
        // 画面からはみ出さない所に置く。
        self.center = CGPoint(x: min(bounds.width - side / 2, max(side / 2, center.x)), y: min(bounds.height - side / 2, max(side / 2, center.y)))
        let back = overlayBackground(radius: side / 2)
        back.frame = self.bounds
        addSubview(back)
        for (n, item) in items.enumerated() {
            let angle = -CGFloat.pi / 2 + 2 * .pi * CGFloat(n) / CGFloat(items.count)
            let b = UIButton.symbol(item.symbol, item.label, size: 20) { [weak self] in item.action(); self?.removeFromSuperview() }
            b.tintColor = item.color ?? .label
            b.bounds = CGRect(x: 0, y: 0, width: 44, height: 44)
            b.center = CGPoint(x: side / 2 + Self.radius * cos(angle), y: side / 2 + Self.radius * sin(angle))
            addSubview(b)
        }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
}

/// スクロール中に上に浮かぶ、今の章の名前。
final class PlaceLabel: UILabel {
    private var hiding: Task<Void, Never>?
    override init(frame: CGRect) {
        super.init(frame: frame)
        font = .preferredFont(forTextStyle: .caption1); textAlignment = .center; textColor = .secondaryLabel
        backgroundColor = UIColor.systemBackground.withAlphaComponent(0.85)
        layer.cornerRadius = 12; clipsToBounds = true; alpha = 0; isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    func flash(_ title: String) {
        guard !title.isEmpty else { return }  // 題名の無い所（表紙など）では、丸だけが見えてしまう
        text = title
        alpha = 1
        superview?.setNeedsLayout()
        hiding?.cancel()
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard let self, !Task.isCancelled else { return }
            UIView.animate(withDuration: 0.3) { self.alpha = 0 }
        }
    }
}
