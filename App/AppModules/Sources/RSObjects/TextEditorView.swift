import RSCanvas
import RSCanvasCore
import RSObjectsCore
import UIKit

/// テキストオブジェクトの編集。オブジェクトの場所に重ねて出し、キーボードを閉じると確定する。
///
/// 編集中は SMD の書き方のまま見せる（`[[box:…]]` など）。組んだ見た目には、確定したときに変わる。
@MainActor
public final class TextEditorView: UIView, UITextViewDelegate {
    private let input = UITextView()
    private var onFinish: (@MainActor (String) -> Void)?
    /// 中身に合わせて高さが変わった（キーボードに隠れないようにスクロールするため）
    public var onResize: @MainActor () -> Void = {}

    /// - Parameters:
    ///   - frame: ステージの上での枠
    ///   - scale: 今のズーム
    ///   - onFinish: 確定した文。前と同じでも呼ぶ
    public init(text: String, frame: CGRect, scale: Double, style: TextStyle, tone: PaperTone, onFinish: @escaping @MainActor (String) -> Void) {
        self.onFinish = onFinish
        super.init(frame: frame)
        let size = switch style { case .title: 13.0; case .body: 9.5; case .note, .caption: 8.0 }
        backgroundColor = tone.paper.uiColor
        layer.borderWidth = 1; layer.borderColor = tone.color(.accent).cgColor; layer.cornerRadius = 4
        input.text = text
        input.font = UIFont(name: "HiraMinProN-W3", size: max(15, size * scale))
        input.textColor = tone.color(.text).uiColor
        input.backgroundColor = .clear
        input.delegate = self
        input.frame = bounds
        input.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(input)
    }
    public required init?(coder: NSCoder) { fatalError("コードからだけ作る") }

    public func begin() { grow(); _ = input.becomeFirstResponder() }
    public func finish() { _ = input.resignFirstResponder() }

    public func textViewDidChange(_ textView: UITextView) { grow() }
    public func textViewDidEndEditing(_ textView: UITextView) {
        let done = onFinish
        onFinish = nil
        removeFromSuperview()
        done?(input.text)
    }

    private func grow() {
        let height = max(44, input.sizeThatFits(CGSize(width: bounds.width, height: .greatestFiniteMagnitude)).height)
        guard abs(height - bounds.height) > 0.5 else { return }
        frame.size.height = height
        onResize()
    }
}
