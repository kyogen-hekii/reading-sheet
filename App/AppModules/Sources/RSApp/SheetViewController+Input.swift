import RSAppCore
import RSCanvasCore
import RSFormat
import RSObjects
import UIKit

/// Pencil の軸の操作・キーボード・ほかのアプリからのドロップ（§5.2、§5.7）。
extension SheetViewController: UIPencilInteractionDelegate, UIDropInteractionDelegate {
    func addInputInteractions() {
        stage.addInteraction(UIPencilInteraction(delegate: self))
        stage.addInteraction(UIDropInteraction(delegate: self))
    }

    // MARK: Pencil

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        act(UIPencilInteraction.preferredTapAction, at: tap.hoverPose?.location)
    }
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        // 録音中のスクイーズは、マイクの再押下と同じ（§5.6 の 1）。
        if isRecording { return finishRecording() }
        act(UIPencilInteraction.preferredSqueezeAction, at: squeeze.hoverPose?.location)
    }
    /// システムの設定に従う。
    private func act(_ action: UIPencilPreferredAction, at point: CGPoint?) {
        guard !services.settings.isReadOnly, focusView == nil else { return }
        var next = tool
        switch action {
        case .switchEraser: next.mode = tool.mode == .eraser ? .pen : .eraser
        case .switchPrevious: next = previousTool ?? tool
        case .showColorPalette, .showInkAttributes, .showContextualPalette: return showPalette(at: point)
        default: return
        }
        previousTool = tool
        choose(next)
    }
    /// ペン先のパレット: ペン 5・消しゴム・投げ縄・マイク・undo（§5.1.2）。
    private func showPalette(at point: CGPoint?) {
        if let palette, palette.superview != nil { palette.removeFromSuperview(); return }
        func set(_ change: @escaping @MainActor (inout ToolState) -> Void) -> @MainActor () -> Void {
            { [weak self] in if let self { var t = self.tool; change(&t); self.choose(t) } }
        }
        let items = tool.presets.enumerated().map { n, p in
            RadialPalette.Item(p.isMarker ? "highlighter" : "circle.fill", "ペン \(n + 1)", p.uiColor, action: set { $0.mode = .pen; $0.preset = n })
        } + [
            .init("eraser", "消しゴム", action: set { $0.mode = .eraser }),
            .init("lasso", "投げ縄", action: set { $0.mode = .lasso }),
            .init("mic", "問う") { [weak self] in self?.beginAsking() },
            .init("arrow.uturn.backward", "取り消す") { [weak self] in self?.undo() },
        ]
        let made = RadialPalette(items, at: point ?? CGPoint(x: stage.bounds.midX, y: stage.bounds.midY), in: stage.bounds)
        stage.addSubview(made)
        palette = made
    }

    // MARK: キーボード

    /// キーを受け取ったら true。文字を打っている間（ほかの欄がキーを受けている間）は、何も取らない。
    func keysBegan(_ presses: Set<UIPress>) -> Bool {
        guard isFirstResponder else { return false }
        for press in presses {
            guard let key = press.key else { continue }
            let isCommand = key.modifierFlags.contains(.command)
            switch key.keyCode {
            case .keyboardZ where isCommand: if key.modifierFlags.contains(.shift) { redo() } else { undo() }
            case .keyboardF where isCommand: openSearch()
            case .keyboardV where isCommand: paste()
            case .keyboardC where isCommand: copy(canvas.selection)
            case .keyboardDeleteOrBackspace where !canvas.selection.isEmpty: document.delete(canvas.selection); clearSelection()
            case .keyboardEscape: if isRecording { cancelRecording() } else { clearSelection() }
            case .keyboardSpacebar:
                // 押している間だけ話す。短く押しただけなら、何もしない。
                spaceHold = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(300))
                    if let self, !Task.isCancelled { self.beginAsking() }
                }
            default: continue
            }
            return true
        }
        return false
    }
    func keysEnded(_ presses: Set<UIPress>) -> Bool {
        guard let hold = spaceHold, presses.contains(where: { $0.key?.keyCode == .keyboardSpacebar }) else { return false }
        hold.cancel()
        spaceHold = nil
        if isRecording { finishRecording() }
        return true
    }

    // MARK: ドロップ

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: any UIDropSession) -> Bool {
        !services.settings.isReadOnly && (session.localDragSession != nil || session.hasItemsConforming(toTypeIdentifiers: Incoming.acceptedTypes))
    }
    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: any UIDropSession) -> UIDropProposal { UIDropProposal(operation: .copy) }
    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: any UIDropSession) {
        let at = stage.viewport.toSheet(session.location(in: stage).core)
        lastTouch = at
        // 図トレイから落としたものは、出典ごと置く。
        let figures = session.items.compactMap { $0.localObject as? BookFigure }
        for (n, f) in figures.enumerated() { place(f, at: at + Point2D(14, 14) * Double(n)) }
        guard figures.isEmpty else { return }
        let providers = session.items.map(\.itemProvider)
        Task { await receive(await Incoming.read(providers), at: at, origin: "drop") }
    }
}
