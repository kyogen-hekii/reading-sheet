import CoreText
import Foundation
import RKTypeset
import RSCanvas
import RSCanvasCore
import Synchronization

/// 組版が使う寸法（§3.4 の `TextMetrics`）。描くとき（`PlaneRenderer`）と同じ `FontBook` の書体を測る。
final class CoreTextMetrics: TextMetrics {
    private struct Key: Hashable { var text: String; var size: Double; var isBold: Bool; var isMath = false }
    private let cache = Mutex<[Key: Double]>([:])

    /// 同じ文字は何度も測るので、覚えておく。書体は `FontBook` が 1 種類に決めているので、`font.family` は見ない（NOTES の要判断）。
    private func width(_ key: Key, _ measure: () -> Double) -> Double {
        if let known = cache.withLock({ $0[key] }) { return known }
        let value = snap(measure())
        cache.withLock { if $0.count > 20_000 { $0.removeAll() }; $0[key] = value }
        return value
    }

    func advance(_ cluster: ArraySlice<Unicode.Scalar>, font: Styles.Font) -> Double {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: cluster)
        let text = String(view)
        return width(Key(text: text, size: font.size, isBold: font.bold)) { FontBook.width(text, FontBook.font(size: font.size, isBold: font.bold)) }
    }
    func ascent(_ font: Styles.Font) -> Double { snap(CTFontGetAscent(FontBook.font(size: font.size, isBold: font.bold))) }
    func descent(_ font: Styles.Font) -> Double { snap(CTFontGetDescent(FontBook.font(size: font.size, isBold: font.bold))) }

    func math(_ tex: String, font: Styles.Font) -> MathSize {
        let w = width(Key(text: tex, size: font.size, isBold: false, isMath: true)) { FontBook.mathWidth(tex, size: font.size) }
        let f = FontBook.math(size: font.size), runs = MathText.runs(tex)
        // 添字の分だけ、上と下に伸ばす。
        let up = runs.contains { $0.level > 0 } ? MathText.superShift * font.size * 0.5 : 0, down = runs.contains { $0.level < 0 } ? MathText.subShift.magnitude * font.size : 0
        return MathSize(width: w, ascent: snap(CTFontGetAscent(f) + up), descent: snap(CTFontGetDescent(f) + down))
    }
}
