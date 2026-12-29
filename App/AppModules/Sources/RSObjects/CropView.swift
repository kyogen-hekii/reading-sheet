import RSCanvas
import RSCanvasCore
import RSFormat
import UIKit

/// 画像の切り抜き（§5.9）。四隅をつまんで範囲を決める。
@MainActor
public final class CropView: UIView {
    private let shade = CAShapeLayer(), outline = CAShapeLayer()
    private var handles: [UIView] = []
    private var part: CGRect
    /// 残す範囲（0〜1）。やめたときは nil
    private var onFinish: (@MainActor (Rect2D?) -> Void)?
    private static let least: CGFloat = 24

    /// - Parameter frame: ステージの上での、画像の枠
    public init(frame: CGRect, onFinish: @escaping @MainActor (Rect2D?) -> Void) {
        self.onFinish = onFinish
        part = CGRect(origin: .zero, size: frame.size)
        super.init(frame: frame)
        shade.fillColor = UIColor(white: 0, alpha: 0.45).cgColor
        shade.fillRule = .evenOdd
        outline.fillColor = UIColor.clear.cgColor; outline.strokeColor = UIColor.white.cgColor; outline.lineWidth = 1.5
        layer.addSublayer(shade); layer.addSublayer(outline)
        for corner in 0..<4 {
            // 見た目は小さく、触れる所は 44pt にする。
            let handle = UIView(frame: CGRect(x: 0, y: 0, width: 44, height: 44))
            let dot = UIView(frame: CGRect(x: 14, y: 14, width: 16, height: 16))
            dot.backgroundColor = .white; dot.layer.cornerRadius = 8; dot.isUserInteractionEnabled = false
            handle.addSubview(dot)
            handle.isAccessibilityElement = true
            handle.accessibilityLabel = ["左上", "右上", "左下", "右下"][corner] + "の角"
            let pan = UIPanGestureRecognizer()
            pan.onFire { [weak self] g in self?.drag(corner, g) }
            handle.addGestureRecognizer(pan)
            addSubview(handle); handles.append(handle)
        }
        let move = UIPanGestureRecognizer()
        move.onFire { [weak self] g in self?.slide(g) }
        addGestureRecognizer(move)
        redraw()
    }
    public required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    /// 角の触れる所は、枠の外にもはみ出す。
    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { bounds.insetBy(dx: -22, dy: -22).contains(point) }

    public func commit() { finish(Rect2D(part.minX / bounds.width, part.minY / bounds.height, part.width / bounds.width, part.height / bounds.height)) }
    public func cancel() { finish(nil) }
    private func finish(_ r: Rect2D?) { let done = onFinish; onFinish = nil; removeFromSuperview(); done?(r) }

    private func drag(_ corner: Int, _ g: UIGestureRecognizer) {
        let p = g.location(in: self), isLeft = corner % 2 == 0, isTop = corner < 2
        let x = min(max(0, p.x), bounds.width), y = min(max(0, p.y), bounds.height)
        let left = isLeft ? min(x, part.maxX - Self.least) : part.minX, right = isLeft ? part.maxX : max(x, part.minX + Self.least)
        let top = isTop ? min(y, part.maxY - Self.least) : part.minY, bottom = isTop ? part.maxY : max(y, part.minY + Self.least)
        part = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        redraw()
    }
    private func slide(_ g: UIGestureRecognizer) {
        guard let pan = g as? UIPanGestureRecognizer else { return }
        let d = pan.translation(in: self)
        pan.setTranslation(.zero, in: self)
        part.origin.x = min(max(0, part.minX + d.x), bounds.width - part.width)
        part.origin.y = min(max(0, part.minY + d.y), bounds.height - part.height)
        redraw()
    }
    private func redraw() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let path = CGMutablePath()
        path.addRect(bounds); path.addRect(part)
        shade.path = path
        outline.path = CGPath(rect: part, transform: nil)
        for (n, h) in handles.enumerated() { h.center = CGPoint(x: n % 2 == 0 ? part.minX : part.maxX, y: n < 2 ? part.minY : part.maxY) }
        CATransaction.commit()
    }
}
