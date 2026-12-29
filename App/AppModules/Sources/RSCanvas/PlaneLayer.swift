import QuartzCore
import RSCanvasCore
import RSFormat
import Synchronization
import UIKit

/// 層 1（ObjectPlane）と層 3（GlyphPlane）の、リージョン 1 つ分のタイル（§3.6）。
///
/// CATiledLayer は裏のスレッドから描く。UIView の `draw` はメインのアクターのものなので、レイヤーの側で描く。
final class PlaneLayer: CATiledLayer {
    private struct Content: Sendable {
        var items: [DisplayItem] = []
        var renderer: PlaneRenderer?
    }
    private let content = Mutex(Content())

    override init() { super.init(); setUp() }
    override init(layer: Any) {
        super.init(layer: layer)
        if let other = layer as? PlaneLayer { let c = other.content.withLock { $0 }; content.withLock { $0 = c } }
    }
    required init?(coder: NSCoder) { super.init(coder: coder); setUp() }

    private func setUp() {
        tileSize = CGSize(width: 1024, height: 1024)
        // 0.25 倍から 8 倍まで、2 倍ごとに描き直す。
        levelsOfDetail = 5; levelsOfDetailBias = 3
        isOpaque = false
    }
    override class func fadeDuration() -> CFTimeInterval { 0 }

    /// 意味ズームの置き換えは、呼ぶ側（ステージ）が済ませておく。タイルの倍率は 2 倍刻みで、画面の倍率とは違うため。
    /// 届いた絵を描き直す。
    func imagesArrived() { setNeedsDisplay() }

    func show(_ items: [DisplayItem], renderer: PlaneRenderer) {
        let changed = content.withLock { c -> Bool in
            defer { c = Content(items: items, renderer: renderer) }
            return c.items != items || c.renderer?.tone != renderer.tone
        }
        if changed { setNeedsDisplay() }
    }

    override func draw(in ctx: CGContext) {
        let c = content.withLock { $0 }
        guard let renderer = c.renderer else { return }
        renderer.draw(c.items, in: ctx, clip: ctx.boundingBoxOfClipPath.core, pixels: abs(Double(ctx.ctm.a)))
    }
}

final class PlaneView: UIView {
    override class var layerClass: AnyClass { PlaneLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false; backgroundColor = .clear; isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    var plane: PlaneLayer { layer as! PlaneLayer }
}

/// 層 1・3・5 だけを重ねて見せるもの（読む幅での表示。§5.1.4）。シートの座標のままの大きさで置き、`transform` で拡大する。
public final class PlaneStackView: UIView {
    private let under = PlaneView(), glyph = PlaneView(), overlay = PlaneView()
    public override init(frame: CGRect) {
        super.init(frame: frame)
        for v in [under, glyph, overlay] { v.autoresizingMask = [.flexibleWidth, .flexibleHeight]; v.frame = bounds; addSubview(v) }
    }
    public required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    public func show(_ planes: PlaneList, renderer: PlaneRenderer) {
        backgroundColor = renderer.tone.paper.uiColor
        under.plane.show(planes.under, renderer: renderer)
        glyph.plane.show(planes.glyph, renderer: renderer)
        overlay.plane.show(planes.overlay, renderer: renderer)
    }
    public func imagesArrived() { under.plane.imagesArrived() }
}
