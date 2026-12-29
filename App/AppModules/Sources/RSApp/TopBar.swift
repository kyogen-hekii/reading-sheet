import RSAppCore
import RSCanvasCore
import UIKit

/// 上のバー（40pt。§5.1.2）。左から、≡・書名・ペン 5 つ・消しゴム・投げ縄・図形・＋・undo・redo・⋯。
final class TopBar: UIView {
    var onLibrary: () -> Void = {}, onTitle: () -> Void = {}, onUndo: () -> Void = {}, onRedo: () -> Void = {}
    var onTool: (ToolState) -> Void = { _ in }
    /// ＋ と ⋯ の中身
    var insertMenu: @MainActor () -> [Command] = { [] }, moreMenu: @MainActor () -> [Command] = { [] }
    /// undo の長押し
    var onHistory: () -> Void = {}
    /// ペンの細かい設定（長押し）
    var onEditPen: (Int, UIView) -> Void = { _, _ in }

    private(set) var tool = ToolState()
    private let back = overlayBackground(radius: 0)
    private lazy var library = UIButton.symbol("line.3.horizontal", "ライブラリ") { [weak self] in self?.onLibrary() }
    private lazy var title = UIButton.text("") { [weak self] in self?.onTitle() }
    private lazy var pens: [UIButton] = (0..<5).map { n in
        let b = UIButton.symbol("circle.fill", "ペン \(n + 1)") { [weak self] in self?.pick(n) }
        // 長押しで、種類・太さ・色を変える。
        b.addInteraction(HoldInteraction { [weak self, weak b] in if let b { self?.onEditPen(n, b) } })
        return b
    }
    private lazy var eraser: UIButton = toolButton("eraser", "消しゴム", .eraser)
    private lazy var lasso: UIButton = toolButton("lasso", "投げ縄", .lasso)
    private lazy var shape: UIButton = toolButton("square.on.circle", "図形", .shape)
    private let plus = UIButton.symbol("plus", "挿入"), more = UIButton.symbol("ellipsis", "そのほか")
    private lazy var undo = UIButton.symbol("arrow.uturn.backward", "取り消す") { [weak self] in self?.onUndo() }
    private lazy var redo = UIButton.symbol("arrow.uturn.forward", "やり直す") { [weak self] in self?.onRedo() }

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(back)
        title.configuration?.titleLineBreakMode = .byTruncatingTail
        for v in [library, title] + pens + [eraser, lasso, shape, plus, undo, redo, more] { addSubview(v) }
        plus.setMenu(isPrimary: true) { [weak self] in self?.insertMenu() ?? [] }
        more.setMenu(isPrimary: true) { [weak self] in self?.moreMenu() ?? [] }
        undo.addInteraction(HoldInteraction { [weak self] in self?.onHistory() })
        eraser.setMenu(isPrimary: false) { [weak self] in self?.eraserMenu() ?? [] }
        lasso.setMenu(isPrimary: false) { [weak self] in self?.lassoMenu() ?? [] }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    private func toolButton(_ symbol: String, _ label: String, _ mode: ToolState.Mode) -> UIButton {
        UIButton.symbol(symbol, label) { [weak self] in self?.change { $0.mode = mode } }
    }
    private func change(_ edit: (inout ToolState) -> Void) { var t = tool; edit(&t); onTool(t) }
    private func pick(_ n: Int) { change { $0.mode = .pen; $0.preset = n } }

    override func layoutSubviews() {
        super.layoutSubviews()
        back.frame = bounds
        // バーは画面の上端から置き、中身は安全な範囲の下の 40pt に並べる。触れる高さは 44pt にする。
        let hit = CGFloat(Chrome.hitSize), y = bounds.height - CGFloat(Chrome.barHeight) - 2, narrow = bounds.width < 700
        let left = safeAreaInsets.left, right = bounds.width - safeAreaInsets.right
        let tools: [UIButton] = pens + [eraser, lasso, shape, plus, undo, redo, more]
        // 狭い窓では、間を詰める。44pt を下回る分は、上下の余りで補う。
        let step = min(hit, (right - left - hit - (narrow ? 0 : 60)) / CGFloat(tools.count))
        library.frame = CGRect(x: left, y: y, width: hit, height: hit)
        for (n, b) in tools.enumerated() { b.frame = CGRect(x: right - step * CGFloat(tools.count - n), y: y, width: step, height: hit) }
        let from = left + hit, to = right - step * CGFloat(tools.count)
        title.frame = CGRect(x: from, y: y, width: max(0, to - from), height: hit)
        title.isHidden = title.frame.width < 40
    }

    func show(title text: String) { title.configuration?.title = text; title.accessibilityHint = "目次を開く" }
    func show(canUndo: Bool, canRedo: Bool) { undo.isEnabled = canUndo; redo.isEnabled = canRedo }
    func show(_ next: ToolState, isReadOnly: Bool) {
        tool = next
        for (n, b) in pens.enumerated() {
            let p = next.presets.indices.contains(n) ? next.presets[n] : PenPreset.standard[n], isOn = next.mode == .pen && next.preset == n
            b.setSymbol(p.isMarker ? "highlighter" : isOn ? "largecircle.fill.circle" : "circle.fill", size: isOn ? 22 : 16)
            b.tintColor = p.uiColor
            b.isSelected = isOn; b.isEnabled = !isReadOnly
        }
        for (b, mode) in [(eraser, ToolState.Mode.eraser), (lasso, .lasso), (shape, .shape)] {
            b.isSelected = next.mode == mode
            b.tintColor = next.mode == mode ? .systemBlue : .label
            b.isEnabled = !isReadOnly || mode == .lasso
        }
        plus.isEnabled = !isReadOnly
        for b in [library, title, plus, undo, redo, more] { b.tintColor = .label }
    }

    private func eraserMenu() -> [Command] {
        let filters: [(EraserSettings.Filter, String)] = [(.pen, "ペン"), (.pencil, "鉛筆"), (.marker, "マーカー"), (.tape, "テープ")]
        return [("precise", "精密（触れた所だけ）"), ("standard", "標準（線の一部）"), ("stroke", "ストローク（線ごと）")].map { raw, name in
            Command(name, isOn: tool.eraserMode == raw) { [weak self] in self?.change { $0.mode = .eraser; $0.eraserMode = raw } }
        } + [
            Command("太さ", "circle", [8.0, 16, 32, 64].map { w in Command("\(Int(w))pt", isOn: tool.eraserWidth == w) { [weak self] in self?.change { $0.mode = .eraser; $0.eraserWidth = w } } }),
            Command("消すもの", "line.3.horizontal.decrease", [Command("すべて", isOn: tool.eraserFilters.isEmpty) { [weak self] in self?.change { $0.eraserFilters = [] } }] + filters.map { f, name in
                Command(name, isOn: tool.eraserFilters.contains(f.rawValue)) { [weak self] in
                    self?.change { t in if let i = t.eraserFilters.firstIndex(of: f.rawValue) { t.eraserFilters.remove(at: i) } else { t.eraserFilters.append(f.rawValue) } }
                }
            }),
            Command("消したら前の道具に戻す", isOn: tool.eraserReturns) { [weak self] in self?.change { $0.eraserReturns.toggle() } },
        ]
    }
    private func lassoMenu() -> [Command] {
        [("freeform", "自由な形"), ("rectangle", "四角")].map { raw, name in Command(name, isOn: tool.lassoShape == raw) { [weak self] in self?.change { $0.mode = .lasso; $0.lassoShape = raw } } }
            + [("both", "すべて"), ("ink", "手書きだけ"), ("objects", "オブジェクトだけ")].map { raw, name in
                Command(name, isOn: tool.lassoTarget == raw) { [weak self] in self?.change { $0.mode = .lasso; $0.lassoTarget = raw } }
            }
    }
}

/// 押し続けたときの操作（ペンの設定、マイクの問い方）。
final class HoldInteraction: NSObject, UIInteraction {
    private(set) weak var view: UIView?
    private let press = UILongPressGestureRecognizer()
    init(_ action: @escaping @MainActor () -> Void) {
        super.init()
        press.onFire { g in if g.state == .began { action() } }
    }
    func willMove(to view: UIView?) { self.view?.removeGestureRecognizer(press) }
    func didMove(to view: UIView?) { self.view = view; view?.addGestureRecognizer(press) }
}

/// ペンのプリセットの設定（§5.9）。種類・太さ・線の種類・色・濃さ。
final class PenEditor: ListController {
    private var preset: PenPreset
    private let onChange: @MainActor (PenPreset) -> Void
    private static let inks: [(String, String)] = [
        ("pen", "ペン"), ("monoline", "均一な線"), ("fountainPen", "万年筆"), ("pencil", "鉛筆"), ("marker", "マーカー"), ("watercolor", "水彩"), ("crayon", "クレヨン"), ("reed", "葦ペン"),
    ]
    private static let colors: [(String, [Double])] = [
        ("黒", [0.08, 0.08, 0.1]), ("赤", [0.85, 0.05, 0.05]), ("青", [0.05, 0.25, 0.8]), ("緑", [0.05, 0.5, 0.25]), ("橙", [0.95, 0.5, 0.05]), ("紫", [0.5, 0.2, 0.7]), ("黄", [1, 0.85, 0.1]), ("灰", [0.5, 0.5, 0.5]),
    ]

    private static let lines: [(LineStyle, String)] = [(.solid, "実線"), (.dashed, "破線"), (.dotted, "点線")]

    init(_ preset: PenPreset, onChange: @escaping @MainActor (PenPreset) -> Void) {
        self.preset = preset; self.onChange = onChange
        super.init(title: "ペン")
        make = { [weak self] in self?.sections() ?? [] }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    private func change(_ edit: (inout PenPreset) -> Void) { edit(&preset); onChange(preset); reload() }
    private func sections() -> [RowSection] {
        let widths: [Double] = preset.isMarker ? [8, 12, 18, 26] : [1.2, 1.8, 2.2, 2.6, 3.4, 5]
        return [
            RowSection("種類", Self.inks.map { raw, name in
                Row(name, accessory: preset.ink == raw ? .check : .none) { [weak self] in
                    // マーカーとペンでは太さの桁が違うので、種類を変えたら合わせる。
                    self?.change { p in let was = p.isMarker; p.ink = raw; if p.isMarker != was { p.width = p.isMarker ? 12 : 2.2 } }
                }
            }),
            RowSection("太さ", widths.map { w in Row(String(format: "%.1fpt", w), accessory: preset.width == w ? .check : .none) { [weak self] in self?.change { $0.width = w } } }),
            RowSection("線の種類", Self.lines.map { line, name in Row(name, accessory: preset.line == line ? .check : .none) { [weak self] in self?.change { $0.line = line } } }),
            RowSection("色", Self.colors.map { name, c in
                Row(name, accessory: Array(preset.color.prefix(3)) == c ? .check : .none) { [weak self] in self?.change { $0.color = c + [$0.color.last ?? 1] } }.with { row in
                    row.picture = { UIImage(systemName: "circle.fill")?.withTintColor(UIColor(red: c[0], green: c[1], blue: c[2], alpha: 1), renderingMode: .alwaysOriginal) }
                }
            }),
            RowSection("濃さ", [0.3, 0.5, 0.8, 1].map { a in Row("\(Int(a * 100))%", accessory: preset.color.last == a ? .check : .none) { [weak self] in self?.change { $0.color[3] = a } } }),
        ]
    }
}
