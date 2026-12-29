import PencilKit
import RSCanvasCore
import RSFormat
import UIKit

/// 起動してすぐ書くための画面（§5.4 A の 2〜3）。最後の画面の絵の上に、キャンバスを 1 枚だけ置く。
///
/// シートの用意ができたら、ここに書かれた線を `CanvasController.take` に渡して、この画面を外す。
@MainActor public final class QuickCanvasView: UIView, PKCanvasViewDelegate {
    public let meta: BootstrapMeta
    /// 書いた線が揃った（引き渡せるようになった）
    public var onSettled: () -> Void = {}
    /// 書いている途中か、離したばかりで、線がまだ `drawing` に入っていない
    public private(set) var isBusy = false
    private var stroke = 0
    private let picture = UIImageView()
    private let canvas = RegionCanvas(isMarker: false, identity: .stableID)
    private let known: Set<UUID>
    /// 書いているペンの線種。この画面では実線で見え、シートに引き渡すと破線・点線になる
    public let dash: InkDash?

    public init(_ loaded: BootstrapStore.Loaded, tool: ToolState, tone: PaperTone, allowsFinger: Bool) {
        meta = loaded.meta
        known = Set(loaded.drawing.strokes.map(\.id))
        let pen = tool.inking.flatMap { $0.isMarker ? nil : $0 } ?? PenPreset.standard[0]
        dash = pen.dash
        super.init(frame: CGRect(x: 0, y: 0, width: loaded.meta.viewWidth, height: loaded.meta.viewHeight))
        backgroundColor = tone.paper.uiColor
        picture.image = loaded.frame
        // 絵は、撮ったときの左上に合わせる。窓の大きさが変わっていても、線と絵はずれない。
        picture.frame = CGRect(x: 0, y: 0, width: loaded.meta.viewWidth, height: loaded.meta.viewHeight)
        addSubview(picture)
        let view = canvas.view
        view.delegate = self
        view.overrideUserInterfaceStyle = tone == .dark ? .dark : .light
        view.drawingPolicy = allowsFinger ? .anyInput : .pencilOnly
        view.drawing = PKDrawing(strokes: loaded.drawing.strokes.map(RegionCanvas.inside))
        view.tool = StrokeBridge.tool(pen)
        view.isDrawingEnabled = tool.inking != nil
        addSubview(view)
    }
    public required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        canvas.view.frame = bounds
        canvas.follow(StageViewport(offset: Point2D(meta.offsetX, meta.offsetY), scale: meta.scale, width: Double(bounds.width), height: Double(bounds.height)), top: meta.regionTop)
    }

    /// ここで書かれた線。座標は `meta.rid` のリージョンの中のもの。
    public var written: [PKStroke] { canvas.view.drawing.strokes.filter { !known.contains($0.id) }.map(RegionCanvas.outside) }

    public func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) { isBusy = true; stroke += 1 }
    public func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        // 線の知らせは、離れた後に来る。来なければ（触れただけのとき）、少し待って済んだことにする。
        let mine = stroke
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            if let self, self.stroke == mine { self.settle() }
        }
    }
    public func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) { if canvas.view.drawingGestureRecognizer.state != .changed { settle() } }
    private func settle() { guard isBusy else { return }; isBusy = false; onSettled() }
}
