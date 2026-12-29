import RSCanvasCore
import RSFormat
import UIKit

/// 選択の枠とハンドル（層 5）。動かしている間は絵だけを動かし、離したときに 1 回だけ変形を返す。
@MainActor public final class SelectionView: UIView {
    /// 画面の座標での変形
    var onTransform: (Affine2D) -> Void = { _ in }
    var onDrag: (Bool) -> Void = { _ in }
    private(set) var isDragging = false
    var picture: UIImage? { didSet { pictureView.image = picture } }

    private let border = CAShapeLayer(), pictureView = UIImageView()
    private let resize = SelectionView.knob("arrow.up.left.and.arrow.down.right"), rotate = SelectionView.knob("arrow.clockwise")
    private var start = CGPoint.zero, base = CGRect.zero

    private static func knob(_ symbol: String) -> UIImageView {
        let v = UIImageView(image: UIImage(systemName: symbol))
        v.contentMode = .center; v.tintColor = .white; v.backgroundColor = .systemBlue
        // 見た目は 24pt、触れる範囲は 44pt（HIG）。
        v.frame = CGRect(x: 0, y: 0, width: 24, height: 24); v.layer.cornerRadius = 12
        v.isUserInteractionEnabled = false
        return v
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.addSublayer(border)
        border.fillColor = nil; border.strokeColor = UIColor.systemBlue.cgColor; border.lineDashPattern = [5, 3]; border.lineWidth = 1
        for v in [pictureView, resize, rotate] { addSubview(v) }
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.onFire { [weak self] g in if let g = g as? UIPanGestureRecognizer { self?.panned(g) } }
        addGestureRecognizer(pan)
    }
    public required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    func show(_ frame: CGRect) {
        transform = .identity
        self.frame = frame
        CATransaction.begin(); CATransaction.setDisableActions(true)
        border.path = CGPath(rect: bounds, transform: nil)
        CATransaction.commit()
        pictureView.frame = bounds.insetBy(dx: 6, dy: 6)
        resize.center = CGPoint(x: bounds.maxX, y: bounds.maxY); rotate.center = CGPoint(x: bounds.maxX, y: bounds.minY)
    }

    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.contains(point) || [resize, rotate].contains { $0.frame.insetBy(dx: -10, dy: -10).contains(point) }
    }

    private enum Handle { case move, resize, rotate }
    private var handle = Handle.move

    private func panned(_ g: UIPanGestureRecognizer) {
        guard let parent = superview else { return }
        let p = g.location(in: parent)
        switch g.state {
        case .began:
            let at = g.location(in: self), moved = g.translation(in: parent)
            start = CGPoint(x: p.x - moved.x, y: p.y - moved.y); base = frame
            let from = CGPoint(x: at.x - moved.x, y: at.y - moved.y)
            handle = resize.frame.insetBy(dx: -10, dy: -10).contains(from) ? .resize : rotate.frame.insetBy(dx: -10, dy: -10).contains(from) ? .rotate : .move
            isDragging = true
            onDrag(true)
        case .changed:
            // UIView の transform は中心を基準に掛かるので、枠の中心からの変形に直して見せる。
            let t = affine(to: p), c = Point2D(Double(base.midX), Double(base.midY)), shown = t.apply(c) - c
            transform = CGAffineTransform(Affine2D(linear: t.linear, translation: shown))
        case .ended:
            let t = affine(to: p)
            isDragging = false
            transform = .identity
            onDrag(false)
            onTransform(t)
        case .cancelled, .failed:
            isDragging = false
            transform = .identity
            onDrag(false)
        default: break
        }
    }

    private func affine(to p: CGPoint) -> Affine2D {
        let c = Point2D(Double(base.midX), Double(base.midY)), a = start.core, b = p.core
        switch handle {
        case .move: return .translation(b - a)
        case .resize:
            // 左上を動かさずに、縦横の比を保って大きさを変える。
            let corner = base.origin.core, k = max(0.1, corner.distance(to: b) / max(1, corner.distance(to: a)))
            return .about(corner, .scale(k))
        case .rotate:
            var turn = atan2(b.y - c.y, b.x - c.x) - atan2(a.y - c.y, a.x - c.x)
            // 90 度ごとに吸着する。
            let quarter = (turn / (.pi / 2)).rounded() * .pi / 2
            if abs(turn - quarter) < 0.06 { turn = quarter }
            return .about(c, .rotation(turn))
        }
    }
}
