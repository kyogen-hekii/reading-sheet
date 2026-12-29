import PencilKit
import RSCanvasCore
import RSFormat
import UIKit

/// undo を PencilKit に任せないキャンバス（§4.17）。undo は自前の 1 系統だけにする。
final class InkCanvasView: PKCanvasView {
    private let silent: UndoManager = {
        let m = UndoManager()
        m.disableUndoRegistration()
        return m
    }()
    override var undoManager: UndoManager? { silent }

    /// 拡大はステージが受け持つ。`minimumZoomScale` などを変えるとピンチの認識器がまた有効になり（iOS 27.3 で確認）、ステージのピンチを横取りするので、始めさせない。
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        g !== pinchGestureRecognizer && super.gestureRecognizerShouldBegin(g)
    }

    /// PencilKit は、指のタップや長押しで自分の選択とメニュー（すべてを選択・空白を挿入）を出す（iOS 27.3 で確認）。
    /// 選択はステージの投げ縄が受け持ち、線を動かすのは op だけなので（§3.6）、描く認識器を残して止める。
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { silenceSelection(in: self) }
    }
    private func silenceSelection(in view: UIView) {
        for g in view.gestureRecognizers ?? [] where g.name?.hasPrefix("com.apple.PencilKit.") == true && type(of: g) != type(of: drawingGestureRecognizer) { g.isEnabled = false }
        for v in view.subviews { silenceSelection(in: v) }
    }

    /// Pencil を受ける範囲（ビューポートの座標）。2 枚が重なっているので、リージョンごとに分ける。
    var catchArea = CGRect.infinite
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        catchArea.contains(superview.map { convert(point, to: $0) } ?? point)
    }
}

/// 書かれた線を op にしたもの。
struct WrittenStroke {
    var sid: UUID
    var placed: PlacedStroke
    var dash: InkDash?
    /// 図形モードで、書いた線の代わりに置く形
    var shape: PKStroke?
}

/// キャンバス 1 枚と、それが受け持つリージョン（§3.6 の「割り当て中」）。
///
/// PencilKit は、中身の範囲（0 から `contentSize` まで）の外では、線を受けず、描きもしない（iOS 27.3 で確認）。
/// 題名の横のような、リージョンの上端より上や左の外にも書けるように、キャンバスの中では全部を `margin` だけ右下にずらす。
/// ずれを知っているのは、このクラスと `inside`・`outside` を呼ぶ所だけで、外に出す線はリージョンのローカル座標に戻す。
@MainActor final class RegionCanvas: NSObject, PKCanvasViewDelegate {
    /// リージョンの原点の、キャンバスの中での位置
    nonisolated static let margin = 4096.0
    /// キャンバスの中身の一辺（拡縮の前）。いちばん長い章と、その下の余白が入る大きさ
    private static let extent = CGSize(width: 16_384, height: 65_536)
    /// リージョンの座標の線を、キャンバスの中の座標にする。
    static func inside(_ s: PKStroke) -> PKStroke { moved(s, margin) }
    /// キャンバスの中の線を、リージョンの座標にする。
    static func outside(_ s: PKStroke) -> PKStroke { moved(s, -margin) }
    private static func moved(_ s: PKStroke, _ by: Double) -> PKStroke {
        var out = s
        out.transform = s.transform.concatenating(CGAffineTransform(translationX: by, y: by))
        return out
    }
    let view = InkCanvasView()
    let isMarker: Bool
    private(set) var rid: String?
    private(set) var ledger: StrokeLedger
    /// 入れてある線の、置き場所
    private(set) var shown: [PlacedStroke] = []
    /// Pencil が触れているか
    private(set) var isTouching = false
    /// 触れている間に届いた中身。離れたら入れる
    private var waiting: (rid: String, strokes: [PlacedStroke], record: (UUID) -> StrokeRecord?)?
    private var isReplacing = false
    /// 書き終えたが、まだ実線のままの破線・点線（U-28）。PencilKit の道具は線種を持てないので、書いている間は実線で見える
    private var solid: [UUID: InkDash] = [:]
    /// 書いたままの線で見えている、図形に替えるもの
    private var shapes: [UUID: PKStroke] = [:]

    /// 新しく書かれた線（キャンバスの中の PKStroke）。戻り値は、付けた sid と、入れ直した後の姿と、線種。
    var onWrite: (RegionCanvas, [PKStroke]) -> [WrittenStroke] = { _, _ in [] }
    var onTouch: (RegionCanvas, Bool) -> Void = { _, _ in }
    /// 離れて、書いた線も届いた。受け持ちを替えてよい
    var onSettled: (RegionCanvas) -> Void = { _ in }
    var onSelection: (RegionCanvas, Set<UUID>) -> Void = { _, _ in }

    init(isMarker: Bool, identity: StrokeIdentity) {
        self.isMarker = isMarker
        ledger = StrokeLedger(identity: identity)
        super.init()
        view.delegate = self
        view.drawingPolicy = .pencilOnly
        view.isOpaque = false
        view.backgroundColor = .clear
        // 指での移動はステージが受け持つ。キャンバス自身は動かさない。
        view.isScrollEnabled = false
        view.scrollsToTop = false
        view.panGestureRecognizer.isEnabled = false
        view.pinchGestureRecognizer?.isEnabled = false
        view.contentInsetAdjustmentBehavior = .never
        view.showsVerticalScrollIndicator = false; view.showsHorizontalScrollIndicator = false
        view.minimumZoomScale = 0.2; view.maximumZoomScale = 12
        // システムの設定でインクの色が変わらないように、明るい外観に固定する。
        view.overrideUserInterfaceStyle = .light
        view.isAccessibilityElement = false
    }

    // MARK: 中身

    /// リージョンの線を入れる。書いている間は、書いた線が届くまで待つ。
    func show(_ strokes: [PlacedStroke], rid: String, record: @escaping (UUID) -> StrokeRecord?) {
        if isBusy { waiting = (rid, strokes, record); return }
        waiting = nil
        guard self.rid != rid || !Self.isSame(shown, strokes) else { shown = strokes; return }
        // 変わっていない線は、入っているものを使い回す（鉛筆などの、保存できない描画の状態も保てる）。
        var kept: [UUID: PKStroke] = [:]
        if self.rid == rid {
            let now = view.drawing.strokes
            for (n, entry) in ledger.entries.enumerated() where n < now.count && solid[entry.sid] == nil && shapes[entry.sid] == nil { kept[entry.sid] = Self.outside(now[n]) }
        }
        let old = Dictionary(shown.map { ($0.sid, $0) }, uniquingKeysWith: { a, _ in a })
        var made: [PKStroke] = [], placed: [PlacedStroke] = []
        for s in strokes {
            if var stroke = kept[s.sid], let before = old[s.sid], before.color == s.color, before.inkType == s.inkType {
                // 書いたばかりの線は、点列そのものが置き場所を含んでいる（transform は恒等）。上書きせず、前の置き場所からの動きだけを足す。
                if before.transform != s.transform {
                    stroke.transform = stroke.transform.concatenating(CGAffineTransform(before.transform).inverted()).concatenating(CGAffineTransform(s.transform))
                }
                made.append(stroke)
            } else if let r = record(s.sid) {
                made.append(StrokeBridge.stroke(r, s))
            } else { continue }
            placed.append(s)
        }
        replace(rid: rid, made, placed)
    }

    /// 中身を丸ごと入れ替える。この間の変化の知らせは、書かれた・消されたとはみなさない。
    /// - Parameter local: リージョンのローカル座標の線
    func replace(rid: String?, _ local: [PKStroke], _ placed: [PlacedStroke]) {
        isReplacing = true
        let strokes = local.map(Self.inside)
        // PKCanvasView は、同じ ID の線を入れ直しても描き直さない（iOS 27.3 で確認）。置き場所や色が変わった線があるときは、いったん空にする。
        let before = Dictionary(view.drawing.strokes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        if strokes.contains(where: { s in before[s.id].map { !Self.looksSame($0, s) } ?? false }) { view.drawing = PKDrawing() }
        self.rid = rid; shown = placed; solid = [:]; shapes = [:]
        view.drawing = PKDrawing(strokes: strokes)
        ledger.reset(zip(placed, strokes).map { .init(sid: $0.sid, face: StrokeBridge.face($1)) })
        isReplacing = false
    }

    private static func looksSame(_ a: PKStroke, _ b: PKStroke) -> Bool {
        isClose(a.transform, b.transform) && a.ink.inkType == b.ink.inkType && a.ink.color == b.ink.color && a.mask?.cgPath == b.mask?.cgPath
    }

    /// `margin` を足し引きしたときの丸めだけの違いは、動いたとみなさない。
    private static func isClose(_ a: CGAffineTransform, _ b: CGAffineTransform) -> Bool {
        zip([a.a, a.b, a.c, a.d, a.tx, a.ty], [b.a, b.b, b.c, b.d, b.tx, b.ty]).allSatisfy { abs($0 - $1) < 1e-6 }
    }

    /// 書き終えた線を、破線・点線・図形に替える。Pencil が触れている間は `drawing` を差し替えないので（§3.6）、続けて書いた分は離れたときにまとめて替わる。
    /// 要Mac確認 S1 (c): 替わる瞬間にちらつかないか。
    private func dashWritten() {
        let strokes = view.drawing.strokes
        guard !solid.isEmpty || !shapes.isEmpty, !isBusy, strokes.count == shown.count else { return }
        replace(rid: rid, zip(shown, strokes).map { StrokeBridge.dashed(shapes[$0.sid] ?? Self.outside($1), solid[$0.sid]) }, shown)
    }

    func release() { waiting = nil; replace(rid: nil, [], []); view.isHidden = true }

    private static func isSame(_ a: [PlacedStroke], _ b: [PlacedStroke]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { x, y in
            x.sid == y.sid && x.color == y.color && x.inkType == y.inkType && x.transform.linear.isClose(to: y.transform.linear)
                && x.transform.translation.distance(to: y.transform.translation) < 0.01
        }
    }

    /// 入っている PKStroke（リージョンのローカル座標）。消しゴムが使う。
    var contents: [(sid: UUID, stroke: PKStroke)] { zip(ledger.entries, view.drawing.strokes).map { ($0.sid, Self.outside($1)) } }

    /// 動かしている間だけ隠す線。op は生まない。
    func hide(_ sids: Set<UUID>) {
        let rest = zip(shown, view.drawing.strokes).filter { !sids.contains($0.0.sid) }
        replace(rid: rid, rest.map { Self.outside($0.1) }, rest.map(\.0))
    }

    // MARK: ステージに合わせる

    /// - Parameter top: リージョンの上端（シートの座標）
    func follow(_ v: StageViewport, top: Double) {
        let scale = CGFloat(v.scale)
        if view.zoomScale != scale { view.zoomScale = scale }  // 要Mac確認 S2: 中身を引き伸ばさず、この倍率で描くか
        let size = CGSize(width: Self.extent.width * scale, height: Self.extent.height * scale)
        if view.contentSize != size { view.contentSize = size }
        let offset = CGPoint(x: (v.offset.x + Self.margin) * v.scale, y: (v.offset.y - top + Self.margin) * v.scale)
        if view.contentOffset != offset { view.contentOffset = offset }
    }

    // MARK: PencilKit から

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        if !isTouching { awaitsStroke = false }
        guard !isReplacing, rid != nil else { return }
        let strokes = view.drawing.strokes
        // 消しゴムと投げ縄はステージが受けるので、キャンバスの中で線が減ることは無い。減っていたら、状態から描き直す（§3.6）。
        let delta = ledger.diff(strokes.map(StrokeBridge.face), isErasing: false)
        if !delta.added.isEmpty {
            let written = onWrite(self, delta.added.map { Self.outside(strokes[$0]) })
            for (n, w) in zip(delta.added, written) {
                ledger.add(.init(sid: w.sid, face: StrokeBridge.face(strokes[n])))
                shown.append(w.placed)
                solid[w.sid] = w.dash
                shapes[w.sid] = w.shape
            }
        }
        if delta.needsRestore { restore() } else { dashWritten() }
    }

    var onRestore: (RegionCanvas) -> Void = { _ in }
    private func restore() { shown = []; ledger.reset([]); onRestore(self) }

    /// 離れたが、書いた線がまだ `drawing` に入っていない
    private var awaitsStroke = false
    /// 書いた直後。次の線がすぐ続くかもしれない
    private var isSettling = false
    /// 書いているか、書いた線がまだ届いていないか、書いた直後。この間に中身や受け持ちを替えると、その線や次の線が消えることがあるので、替えずに待つ。
    var isBusy: Bool { isTouching || awaitsStroke || isSettling }
    /// 書いた後、中身を替えずに待つ長さ（10 ミリ秒の何回分か）
    private static let settling = 25
    /// 離れた回数。続けて書いたとき、前の回の後始末が次の線を待たずに走らないようにする
    private var lifts = 0
    private var isCancelling = false
    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) { isTouching = true; awaitsStroke = false; onTouch(self, true) }
    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) { if isTouching { ended(expectsStroke: !isCancelling) } }

    private func ended(expectsStroke: Bool) {
        isTouching = false
        awaitsStroke = expectsStroke
        isSettling = expectsStroke
        lifts += 1
        onTouch(self, false)
        // 書いた線の知らせ（drawingDidChange）は、離れた後に来る。触れただけで線にならなかったときは来ないので、待つのは 0.3 秒まで。
        let mine = lifts
        Task { [weak self] in
            var n = 0
            while expectsStroke, self?.lifts == mine, n < Self.settling || (n < 30 && self?.awaitsStroke == true) {
                try? await Task.sleep(for: .milliseconds(10))
                n += 1
            }
            guard let self, !self.isTouching, self.lifts == mine else { return }
            self.awaitsStroke = false; self.isSettling = false
            self.dashWritten()
            if let w = self.waiting { self.show(w.strokes, rid: w.rid, record: w.record) }
            self.onSettled(self)
        }
    }
    func canvasViewSelectionDidChange(_ canvasView: PKCanvasView) { onSelection(self, view.selection) }

    /// 書いている途中の線を捨てる（図形補正で、描いた線の代わりに形を置くとき）。
    func cancelStroke() {
        isCancelling = true
        view.drawingGestureRecognizer.isEnabled = false  // 途中の線は残らない（iOS 27.3 で確認）
        view.drawingGestureRecognizer.isEnabled = true
        isCancelling = false
        if isTouching { ended(expectsStroke: false) }
    }
}
