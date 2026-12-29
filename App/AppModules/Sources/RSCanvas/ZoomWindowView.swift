import PencilKit
import RSCanvasCore
import RSFormat
import UIKit

/// ズームウィンドウ（§5.1.3）。画面の下の帯に紙の一部を大きく映し、読むズームのまま、小さな字を書く。
///
/// 映すのは絵で、その上にキャンバスを 1 枚だけ置く。書いた線はすぐにシートのものになり、絵を撮り直してキャンバスを空に戻す。
/// 要Mac確認: 撮り直しの一瞬に、線がちらつかないか。鉛筆などの質感が、絵と実物で違って見えないか。
@MainActor public final class ZoomWindowView: UIView {
    public static let barHeight: CGFloat = 40
    public var onClose: () -> Void = {}
    /// 映す所が変わった（シートの座標）。帯に隠れないように、紙を動かす
    public var onAim: (Rect2D) -> Void = { _ in }

    private unowned let controller: CanvasController
    private let picture = UIImageView(), pane = UIView(), bar = UIView(), ink: RegionCanvas
    private var lens: ZoomWindow?
    private let scale: Double
    private var advancing: Task<Void, Never>?
    private var start: Point2D

    /// - Parameters:
    ///   - start: 書き始める所（シートの座標）
    ///   - scale: 帯の倍率
    public init(_ controller: CanvasController, at start: Point2D, scale: Double) {
        self.controller = controller; self.start = start; self.scale = scale
        ink = RegionCanvas(isMarker: false, identity: controller.plan.identity)
        super.init(frame: .zero)
        backgroundColor = .secondarySystemBackground
        layer.borderColor = UIColor.systemBlue.cgColor; layer.borderWidth = 1
        pane.clipsToBounds = true
        for v in [picture, ink.view] { pane.addSubview(v) }
        for v in [pane, bar] { addSubview(v) }
        let buttons: [(String, String, @MainActor (ZoomWindowView) -> Void)] = [
            ("xmark", "閉じる", { $0.onClose() }), ("arrow.left", "左へ", { $0.move { $0.step(right: false) } }), ("arrow.right", "右へ", { $0.move { $0.step(right: true) } }),
            ("arrow.turn.down.left", "次の行", { $0.move { $0.newline() } }),
        ]
        for (symbol, label, action) in buttons {
            let b = UIButton(configuration: .plain(), primaryAction: UIAction { [weak self] _ in if let self { action(self) } })
            b.configuration?.image = UIImage(systemName: symbol)
            b.accessibilityLabel = label
            bar.addSubview(b)
        }
        ink.onWrite = { [weak self] c, strokes in
            guard let self else { return [] }
            let made = self.controller.written(strokes, on: c)
            self.wrote(made.map(\.placed))
            return made
        }
        ink.view.drawingPolicy = controller.allowsFingerDrawing ? .anyInput : .pencilOnly
    }
    public required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let before = pane.bounds.size
        bar.frame = CGRect(x: 0, y: 0, width: bounds.width, height: Self.barHeight)
        for (n, b) in bar.subviews.enumerated() { b.frame = CGRect(x: n == 0 ? 4 : bounds.width - CGFloat(4 - n) * 52, y: 0, width: 48, height: Self.barHeight) }
        pane.frame = CGRect(x: 0, y: Self.barHeight, width: bounds.width, height: max(0, bounds.height - Self.barHeight))
        picture.frame = pane.bounds; ink.view.frame = pane.bounds
        guard pane.bounds.size != before, pane.bounds.height > 0, pane.bounds.width > 0 else { return }
        lens = ZoomWindow(at: lens.map { Point2D($0.target.x, $0.target.center.y) } ?? start, pane: (Double(pane.bounds.width), Double(pane.bounds.height)), scale: scale, paper: controller.scene.width)
        show()
    }

    /// 紙の上で触った所を映す。
    public func aim(at p: Point2D) { move { $0.aim(at: p) } }
    public func setTool(_ tool: ToolState, isReadOnly: Bool) {
        let pen = isReadOnly ? nil : tool.inking
        ink.view.isDrawingEnabled = pen != nil
        if let pen { ink.view.tool = StrokeBridge.tool(pen) }
    }

    private func move(_ change: (inout ZoomWindow) -> Void) {
        guard !ink.isTouching, var w = lens else { return }
        advancing?.cancel()
        change(&w)
        lens = w
        show()
    }
    private func show() {
        guard let target = lens?.target else { return }
        controller.aim = target
        onAim(target)
        refresh()
    }
    /// シートが変わった（自分の書いた線が入った、答えが来た、undo した）。
    public func refresh() {
        guard let target = lens?.target, let rid = controller.scene.region(atY: target.center.y)?.rid, let top = controller.scene.top(of: rid) else { return }
        picture.image = controller.picture(of: target, scale: scale)
        // 書いている間の線の色も、紙の明るさに合わせる（ほかのキャンバスと同じ）。
        ink.view.overrideUserInterfaceStyle = controller.renderer.tone == .dark ? .dark : .light
        // 線はもう絵に入っている。書いている途中なら、離れてから空になる。
        ink.show([], rid: rid, record: controller.record)
        ink.view.isHidden = false
        ink.follow(StageViewport(offset: target.origin, scale: scale, width: Double(pane.bounds.width), height: Double(pane.bounds.height)), top: top)
    }
    /// 書き進めたら、帯を右へ進める。字の途中で動かないように、ペンが離れて少したってから。
    private func wrote(_ strokes: [PlacedStroke]) {
        guard let last = strokes.last, let top = controller.scene.top(of: last.placed.rid) else { return }
        let box = last.bounds.offsetBy(Point2D(0, top))
        advancing?.cancel()
        advancing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled, !self.ink.isTouching, var w = self.lens, w.wrote(box) else { return }
            self.lens = w
            self.show()
        }
    }
    /// 閉じる前に呼ぶ。
    public func end() { advancing?.cancel(); controller.aim = nil }
}
