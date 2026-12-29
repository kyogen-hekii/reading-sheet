import RSCanvasCore
import UIKit

/// コピーしたもの。アプリの中では手書きのまま貼れるように中身を持っておき、ほかのアプリには絵として渡す。
@MainActor
public final class Clipboard<Content> {
    private var held: (content: Content, change: Int)?
    public init() {}

    public func put(_ content: Content, picture: UIImage, text: String?) {
        var item: [String: Any] = [:]
        if let png = picture.pngData() { item["public.png"] = png }
        if let text, !text.isEmpty { item["public.utf8-plain-text"] = text }
        UIPasteboard.general.items = [item]
        held = (content, UIPasteboard.general.changeCount)
    }
    /// 最後にコピーしたのがこのアプリなら、その中身。
    public var own: Content? { held.flatMap { $0.change == UIPasteboard.general.changeCount ? $0.content : nil } }
    public var hasContent: Bool { own != nil || UIPasteboard.general.numberOfItems > 0 }
    /// ほかのアプリの分。中身を読むと、システムが許可を聞く（貼り付けの操作のときだけ呼ぶ）。
    public var foreign: [NSItemProvider] { UIPasteboard.general.itemProviders }
}
