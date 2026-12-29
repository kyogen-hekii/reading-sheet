import RSCanvas
import RSCanvasCore
import UIKit

/// メニューとボタンの 1 項目。
@MainActor struct Command {
    var title: String
    var symbol: String?
    /// 記号に付ける色。nil なら、メニューの文字と同じ色
    var tint: UIColor?
    var isOn = false
    var isDestructive = false
    var isEnabled = true
    var children: [Command] = []
    var action: @MainActor () -> Void = {}

    init(_ title: String, _ symbol: String? = nil, isOn: Bool = false, isDestructive: Bool = false, isEnabled: Bool = true, action: @escaping @MainActor () -> Void) {
        self.title = title; self.symbol = symbol; self.isOn = isOn; self.isDestructive = isDestructive; self.isEnabled = isEnabled; self.action = action
    }
    init(_ title: String, _ symbol: String? = nil, _ children: [Command]) { self.title = title; self.symbol = symbol; self.children = children }

    var element: UIMenuElement {
        var image = symbol.flatMap { UIImage(systemName: $0) }
        if let tint { image = image?.withTintColor(tint, renderingMode: .alwaysOriginal) }
        if !children.isEmpty { return UIMenu(title: title, image: image, children: children.map(\.element)) }
        var attributes: UIMenuElement.Attributes = []
        if isDestructive { attributes.insert(.destructive) }
        if !isEnabled { attributes.insert(.disabled) }
        return UIAction(title: title, image: image, attributes: attributes, state: isOn ? .on : .off) { [action] _ in action() }
    }
}

extension UIButton {
    /// 記号だけのボタン。触れる範囲は、置く側が 44pt にする。
    static func symbol(_ name: String, _ label: String, size: CGFloat = 17, _ action: @escaping @MainActor () -> Void = {}) -> UIButton {
        var c = UIButton.Configuration.plain()
        c.contentInsets = .zero
        let b = UIButton(configuration: c, primaryAction: UIAction { _ in action() })
        b.setSymbol(name, size: size)
        b.accessibilityLabel = label
        return b
    }
    static func text(_ title: String, isFilled: Bool = false, _ action: @escaping @MainActor () -> Void = {}) -> UIButton {
        var c = isFilled ? UIButton.Configuration.filled() : UIButton.Configuration.plain()
        c.title = title
        c.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 10, bottom: 6, trailing: 10)
        return UIButton(configuration: c, primaryAction: UIAction { _ in action() })
    }
    func setSymbol(_ name: String, size: CGFloat = 17) {
        configuration?.image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size))
    }
    /// - Parameter isPrimary: タップで開く。false なら長押しで開く
    func setMenu(isPrimary: Bool, _ commands: @escaping @MainActor () -> [Command]) {
        // 開くたびに作り直す。印と、使えるかどうかを今の状態に合わせるため。
        menu = UIMenu(children: [UIDeferredMenuElement.uncached { done in done(commands().map(\.element)) }])
        showsMenuAsPrimaryAction = isPrimary
    }
}

extension UIViewController {
    /// 今いちばん手前の画面の上に出す。前の画面が閉じている途中なら、閉じきるのを待つ（途中に出そうとすると、UIKit は何もしない）。
    func presentSoon(_ controller: UIViewController) {
        guard let front = presentedViewController else { return present(controller, animated: true) }
        guard front.isBeingDismissed else { return front.presentSoon(controller) }
        Task { [weak self] in
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(50))
                if self?.presentedViewController == nil { break }
            }
            self?.present(controller, animated: true)
        }
    }
    /// 触れた点から出すメニュー。
    func showMenu(_ commands: [Command], at rect: CGRect, title: String? = nil) {
        let sheet = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        for c in commands {
            sheet.addAction(UIAlertAction(title: c.title, style: c.isDestructive ? .destructive : .default) { [weak self] _ in
                // 中に項目があれば、続けて開く。
                if c.children.isEmpty { c.action() } else { self?.showMenu(c.children, at: rect, title: c.title) }
            })
            sheet.actions.last?.isEnabled = c.isEnabled
        }
        sheet.popoverPresentationController?.sourceView = view
        sheet.popoverPresentationController?.sourceRect = rect
        presentSoon(sheet)
    }
    /// 1 行を書いてもらう。
    func ask(_ title: String, message: String? = nil, text: String = "", placeholder: String = "", done: String = "保存", _ action: @escaping @MainActor (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { $0.text = text; $0.placeholder = placeholder }
        alert.addAction(UIAlertAction(title: "やめる", style: .cancel))
        alert.addAction(UIAlertAction(title: done, style: .default) { [weak alert] _ in action(alert?.textFields?.first?.text ?? "") })
        presentSoon(alert)
    }
    func confirm(_ title: String, message: String? = nil, done: String, isDestructive: Bool = false, _ action: @escaping @MainActor () -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "やめる", style: .cancel))
        alert.addAction(UIAlertAction(title: done, style: isDestructive ? .destructive : .default) { _ in action() })
        presentSoon(alert)
    }
    /// 知らせるだけ。
    func tell(_ title: String, _ message: String? = nil) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "閉じる", style: .cancel))
        presentSoon(alert)
    }
    /// 下から出すシート（中の高さから、大きくもできる）。
    func presentSheet(_ controller: UIViewController, startsLarge: Bool = false) {
        let nav = UINavigationController(rootViewController: controller)
        controller.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak nav] _ in nav?.dismiss(animated: true) })
        nav.modalPresentationStyle = .formSheet
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.selectedDetentIdentifier = startsLarge ? .large : .medium
            sheet.prefersGrabberVisible = true
        }
        presentSoon(nav)
    }
}

/// 複数の窓が同じものを見るための知らせ。見ている側が消えたら、自動で外れる。
@MainActor final class Signal<Value> {
    private struct Entry { weak var owner: AnyObject?; var body: @MainActor (Value) -> Void }
    private var entries: [Entry] = []
    func add(_ owner: AnyObject, _ body: @escaping @MainActor (Value) -> Void) { entries.append(Entry(owner: owner, body: body)) }
    func send(_ value: Value) {
        entries.removeAll { $0.owner == nil }
        for e in entries { e.body(value) }
    }
}

/// 紙の上に重ねる UI の下地。
@MainActor func overlayBackground(radius: CGFloat) -> UIVisualEffectView {
    let v = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    v.layer.cornerRadius = radius
    v.clipsToBounds = true
    return v
}

extension PenPreset {
    var uiColor: UIColor { UIColor(red: color[0], green: color[1], blue: color[2], alpha: 1) }
}

func clock(_ seconds: Double) -> String { let s = Int(max(0, seconds)); return String(format: "%d:%02d", s / 60, s % 60) }
