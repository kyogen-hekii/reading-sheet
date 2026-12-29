import PencilKit
import RSCanvasCore
import RSFormat
import UIKit

/// 5 層のステージ（§3.6）。スクロールとズームは `scroller` の 1 か所で受け、全部の層をその位置に合わせる。
///
/// 下から: 紙 → ObjectPlane → マーカーの写し → マーカーのキャンバス → GlyphPlane → ペンの写し → ペンのキャンバス → OverlayPlane → 選択など。
@MainActor public final class SheetStageView: UIView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    /// シートの座標で中身を置く台。
    final class Host: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            layer.anchorPoint = .zero
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
        func follow(_ v: StageViewport) {
            transform = CGAffineTransform(scaleX: v.scale, y: v.scale)
            center = CGPoint(x: -v.offset.x * v.scale, y: -v.offset.y * v.scale)
        }
    }

    /// 重ねて置くだけの台。中の部品には触れるが、台そのものは素通しにする（止めると、下のキャンバスに Pencil が届かない）。
    final class Tray: UIView {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            let hit = super.hitTest(point, with: event)
            return hit === self ? nil : hit
        }
    }

    let scroller = UIScrollView()
    private let sizer = UIView()
    /// 時刻の表示のタップを受ける役。システムは、触れられるスクロールビューにしか知らせない（`scroller` は触れられない）
    private let topCatcher = UIScrollView()
    let under = Host(), markerCopies = Host(), glyph = Host(), penCopies = Host(), overlay = Host()
    let markerCanvases = Tray(), penCanvases = Tray()
    /// 選択の枠、レーザー、指さし（画面の座標）
    let tools = Tray()

    public private(set) var viewport = StageViewport()
    public internal(set) var zoom = ZoomModel(viewWidth: 1, viewHeight: 1)
    /// 「書く」の倍率（設定）
    public var writeScale: Double { get { zoom.writeScale } set { zoom.writeScale = newValue; applyLimits() } }
    private var contentHeight = 0.0

    var onViewport: (StageViewport) -> Void = { _ in }
    /// 動き始めた・止まった（アプリが動かしたときも）
    var onMotion: (Bool) -> Void = { _ in }
    /// 指で動かし始めた。答えへの追従をやめ、上のバーを隠すため
    public var onDrag: () -> Void = {}
    public let tap = UITapGestureRecognizer(), doubleTap = UITapGestureRecognizer()
    public let undoTap = UITapGestureRecognizer(), redoTap = UITapGestureRecognizer(), press = UILongPressGestureRecognizer()
    /// 時刻の表示の所をタップした。先頭へ跳ぶ代わりに、上のバーを戻すのに使う
    public var onTopTap: () -> Void = {}
    /// 指が触れたときの見えている範囲。動かしたのか、タップなのかを見分ける
    private var touched = StageViewport()
    let tracker = PencilTracker()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        scroller.delegate = self
        scroller.contentInsetAdjustmentBehavior = .never
        scroller.showsVerticalScrollIndicator = false; scroller.showsHorizontalScrollIndicator = false
        scroller.alwaysBounceVertical = true
        scroller.addSubview(sizer)
        // scroller は位置を持つだけで、何も描かず、触れもしない。認識器だけをステージに移す。
        scroller.isUserInteractionEnabled = false
        scroller.scrollsToTop = false
        topCatcher.delegate = self
        topCatcher.contentInsetAdjustmentBehavior = .never
        topCatcher.showsVerticalScrollIndicator = false
        for v in [topCatcher, scroller, under, markerCopies, markerCanvases, glyph, penCopies, penCanvases, overlay, tools] { addSubview(v) }
        tools.isUserInteractionEnabled = true

        let finger = Self.finger
        scroller.panGestureRecognizer.allowedTouchTypes = finger
        addGestureRecognizer(scroller.panGestureRecognizer)

        doubleTap.numberOfTapsRequired = 2
        undoTap.numberOfTouchesRequired = 2; redoTap.numberOfTouchesRequired = 3
        tap.require(toFail: doubleTap)
        undoTap.require(toFail: redoTap)
        for g in [tap, doubleTap, undoTap, redoTap, press] { g.allowedTouchTypes = finger; g.delegate = self; addGestureRecognizer(g) }
        tracker.delegate = self; tracker.isEnabled = false
        addGestureRecognizer(tracker)
        setTone(.light)
    }
    public required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    var scrollsWithTwoFingers = false { didSet { scroller.panGestureRecognizer.minimumNumberOfTouches = scrollsWithTwoFingers ? 2 : 1 } }

    func setTone(_ tone: PaperTone) { backgroundColor = tone.paper.uiColor }

    public override func layoutSubviews() {
        super.layoutSubviews()
        for v in [scroller, markerCanvases, penCanvases, tools] where v.frame != bounds { v.frame = bounds }
        if topCatcher.frame != bounds {
            topCatcher.frame = bounds
            // 先頭にいると知らせが来ないので、少しだけ送っておく。
            topCatcher.contentSize = CGSize(width: bounds.width, height: bounds.height + 10); topCatcher.contentOffset.y = 10
        }
        guard bounds.width > 0, zoom.viewWidth != Double(bounds.width) || zoom.viewHeight != Double(bounds.height) else { return }
        let wasFitting = abs(viewport.scale / zoom.fit - 1) < 0.01, center = viewport.visible.center
        zoom.viewWidth = Double(bounds.width); zoom.viewHeight = Double(bounds.height)
        // 向きが変わっても、画面の中央の高さと、「幅に合わせる」を保つ。
        applyLimits()
        if viewport.width > 0 { move(to: Point2D(viewport.offset.x, center.y - zoom.viewHeight / 2 / viewport.scale), scale: wasFitting ? zoom.fit : viewport.scale, animated: false) }
        read()
    }

    private static let finger = [NSNumber(value: UITouch.TouchType.direct.rawValue), NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]

    private func applyLimits() {
        scroller.minimumZoomScale = CGFloat(zoom.minimum); scroller.maximumZoomScale = CGFloat(zoom.maximum)
        // ピンチの認識器は、拡大できる範囲を決めて初めて作られる（iOS 27.3 で確認）。できたらステージに移す。
        if let pinch = scroller.pinchGestureRecognizer, pinch.view !== self { pinch.allowedTouchTypes = Self.finger; addGestureRecognizer(pinch) }
    }

    /// シートの大きさが変わった。`keeping` のリージョンの、画面の上での位置を保つ（§4.16 の 4）。
    func setContent(width: Double, height: Double, shift: Double) {
        zoom.sheetWidth = width; contentHeight = height
        applyLimits()
        let scale = scroller.zoomScale
        sizer.frame = CGRect(x: 0, y: 0, width: width * Double(scale), height: height * Double(scale))
        sizer.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        scroller.contentSize = sizer.frame.size
        if shift != 0 { scroller.contentOffset.y += CGFloat(shift) * scale }
        centerNarrowSheet()
        read()
    }

    /// 下のパネルなどに隠れる分
    public var bottomInset: CGFloat = 0 { didSet { centerNarrowSheet() } }
    /// 時刻の表示と上のバーに隠れる分。シートの先頭だけ、この分だけ下げて見せる
    public var topInset: CGFloat = 0 { didSet { centerNarrowSheet() } }

    private func centerNarrowSheet() {
        let side = max(0, (scroller.bounds.width - scroller.contentSize.width) / 2)
        // 最後の行も画面の中ほどまで上げられるようにする（下の端は書きにくい）。
        scroller.contentInset = UIEdgeInsets(top: topInset, left: side, bottom: bottomInset + scroller.bounds.height * 0.4, right: side)
    }

    // MARK: 動かす

    /// - Parameter offset: 画面の左上に来る、シートの座標
    public func move(to offset: Point2D, scale: Double? = nil, animated: Bool) {
        let k = CGFloat(min(zoom.maximum, max(zoom.minimum, scale ?? viewport.scale)))
        let apply = { [self] in
            if scroller.zoomScale != k { scroller.zoomScale = k; centerNarrowSheet() }
            let limit = max(-scroller.contentInset.top, scroller.contentSize.height + scroller.contentInset.bottom - scroller.bounds.height)
            let side = -scroller.contentInset.left
            let x = scroller.contentInset.left > 0 ? side : min(max(0, CGFloat(offset.x) * k), max(0, scroller.contentSize.width - scroller.bounds.width))
            // 先頭へ行くときは、題名がバーに隠れない所まで下げる。
            scroller.contentOffset = CGPoint(x: x, y: offset.y <= 0 ? -topInset : min(limit, CGFloat(offset.y) * k))
            read()
        }
        guard animated else { return apply() }
        onMotion(true)
        UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .allowUserInteraction], animations: apply) { [weak self] _ in self?.onMotion(false) }
    }

    /// 停止点へ。`anchor`（画面の点）の下の所を動かさない。
    public func zoom(to stop: ZoomModel.Stop, anchor: CGPoint? = nil) { zoom(scale: zoom.scale(stop), anchor: anchor) }
    public func zoom(scale: Double, anchor: CGPoint? = nil) {
        let a = (anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)).core, p = viewport.toSheet(a)
        move(to: Point2D(p.x - a.x / scale, p.y - a.y / scale), scale: scale, animated: true)
    }
    /// この範囲（シートの座標）が見えるように。
    public func zoom(to rect: Rect2D) {
        let scale = min(zoom.maximum, max(zoom.minimum, min(zoom.viewWidth / max(rect.width, 1), zoom.viewHeight / max(rect.height, 1)) * 0.9))
        move(to: Point2D(rect.center.x - zoom.viewWidth / 2 / scale, rect.center.y - zoom.viewHeight / 2 / scale), scale: scale, animated: true)
    }

    private func read() {
        let k = Double(scroller.zoomScale)
        let v = StageViewport(offset: Point2D(Double(scroller.contentOffset.x) / k, Double(scroller.contentOffset.y) / k), scale: k,
                              width: Double(bounds.width), height: Double(bounds.height))
        guard v != viewport else { return }
        viewport = v
        for h in [under, markerCopies, glyph, penCopies, overlay] { h.follow(v) }
        onViewport(v)
    }

    public func viewForZooming(in scrollView: UIScrollView) -> UIView? { sizer }
    public func scrollViewShouldScrollToTop(_ scrollView: UIScrollView) -> Bool { onTopTap(); return false }
    public func scrollViewDidScroll(_ scrollView: UIScrollView) { if scrollView === scroller { read() } }
    public func scrollViewDidZoom(_ scrollView: UIScrollView) { centerNarrowSheet(); read() }
    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) { onDrag(); onMotion(true) }
    public func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) { onDrag(); onMotion(true) }
    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) { if !decelerate { onMotion(false) } }
    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { onMotion(false) }
    public func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        let settled = zoom.settled(Double(scale))
        if abs(settled - Double(scale)) > 1e-4 { zoom(scale: settled) } else { onMotion(false) }
    }

    // MARK: 認識器どうしの関係

    public func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        // 2 本指・3 本指のタップは、ピンチの始まりと同時に見ておく。
        g === undoTap || g === redoTap || other === undoTap || other === redoTap
    }
    /// 複数の指のタップは、指の真ん中が動かなければ成り立つので、短いピンチも「取り消す」になってしまう。紙が動いていたら、タップにしない。
    public override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === undoTap || g === redoTap else { return super.gestureRecognizerShouldBegin(g) }
        return abs(viewport.scale / touched.scale - 1) < 0.02 && viewport.offset.distance(to: touched.offset) * viewport.scale < 12
    }
    /// 上に載っているもの（選択のハンドル、カードのボタン）に触れたら、紙のタップにはしない。
    public func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if g === undoTap, undoTap.numberOfTouches == 0 { touched = viewport }
        guard let view = touch.view else { return true }
        // キャンバスは、触れた所を中の部品で受けることがある（描けなくしてあるとき）。
        return view === self || view === tools || view.isDescendant(of: penCanvases) || view.isDescendant(of: markerCanvases)
    }
}
