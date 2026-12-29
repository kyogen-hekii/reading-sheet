import RSCanvasCore
import RSFormat
import UIKit
#if canImport(UIKit.UIGestureRecognizerSubclass)
import UIKit.UIGestureRecognizerSubclass
#endif

// ターゲットとアクション（セレクタ）を使うのは、このファイルだけにする。Linux での型の検査では使えないため。
#if canImport(ObjectiveC)
import ObjectiveC

@MainActor private final class GestureTarget: NSObject {
    let body: @MainActor (UIGestureRecognizer) -> Void
    init(_ body: @escaping @MainActor (UIGestureRecognizer) -> Void) { self.body = body }
    @objc func fire(_ g: UIGestureRecognizer) { body(g) }
}
@MainActor private var targetsKey: UInt8 = 0

extension UIGestureRecognizer {
    /// 状態が変わるたびに呼ぶ。
    @discardableResult public func onFire(_ body: @escaping @MainActor (UIGestureRecognizer) -> Void) -> Self {
        let target = GestureTarget(body)
        addTarget(target, action: #selector(GestureTarget.fire(_:)))
        let all = (objc_getAssociatedObject(self, &targetsKey) as? [GestureTarget] ?? []) + [target]
        objc_setAssociatedObject(self, &targetsKey, all, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return self
    }
}
#else
extension UIGestureRecognizer {
    @discardableResult public func onFire(_ body: @escaping @MainActor (UIGestureRecognizer) -> Void) -> Self { self }
}
#endif

/// Pencil の軌跡をそのまま渡す認識器。消しゴム・投げ縄・指さし・レーザーと、図形補正の「止めた」の検出に使う。
@MainActor final class PencilTracker: UIGestureRecognizer {
    struct Sample { var point: CGPoint; var time: TimeInterval }
    var onBegin: (Sample) -> Void = { _ in }
    var onMove: ([Sample]) -> Void = { _ in }
    /// 終わり（取り消しなら false）
    var onEnd: (Bool) -> Void = { _ in }
    /// ほかの認識器（キャンバスの描画）と同時に動き、邪魔をしない
    var isPassive = false { didSet { cancelsTouchesInView = !isPassive; delaysTouchesEnded = false } }
    private weak var tracked: UITouch?

    init() {
        super.init(target: nil, action: nil)
        allowedTouchTypes = [NSNumber(value: UITouch.TouchType.pencil.rawValue)]
    }
    /// 指でも使えるようにする（Pencil の無いとき。設定）
    var allowsFinger = false {
        didSet {
            allowedTouchTypes = (allowsFinger ? [UITouch.TouchType.pencil, .direct] : [.pencil]).map { NSNumber(value: $0.rawValue) }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracked == nil, let touch = touches.first else { for t in touches { ignore(t, for: event) }; return }
        tracked = touch
        if !isPassive { state = .began }
        onBegin(Sample(point: touch.preciseLocation(in: view), time: touch.timestamp))
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        if !isPassive { state = .changed }
        onMove((event.coalescedTouches(for: touch) ?? [touch]).map { Sample(point: $0.preciseLocation(in: view), time: $0.timestamp) })
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        tracked = nil
        onEnd(true)
        state = isPassive ? .failed : .ended
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch = tracked, touches.contains(touch) else { return }
        tracked = nil
        onEnd(false)
        state = isPassive ? .failed : .cancelled
    }
    override func reset() { super.reset(); tracked = nil }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { !isPassive }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { !isPassive }
}
