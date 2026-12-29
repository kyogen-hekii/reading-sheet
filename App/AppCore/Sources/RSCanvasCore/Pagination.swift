import Foundation
import RSFormat

/// 書き出しのページ割り（§5.9: シートは A4 の高さで分割するのが既定）。
public enum Pagination {
    /// 切る位置の候補を優先して、行や図の途中で切らないように分ける。
    ///
    /// - Parameters:
    ///   - solids: 途中で切りたくないもの（行・図・カード・手書き）の枠。シートの座標
    ///   - minimumFill: 前倒しで切るときも、ページの高さのこれだけは埋める
    /// - Returns: ページごとの、シートの y の範囲。すき間なく全体を覆う
    public static func pages(height: Double, pageHeight: Double, solids: [Rect2D], minimumFill: Double = 0.6) -> [Range<Double>] {
        guard height > 0, pageHeight > 0 else { return [] }
        let spans = solids.filter { $0.height > 0 && $0.height < pageHeight * (1 - minimumFill) }.map { ($0.y, $0.maxY) }.sorted { $0.0 < $1.0 }
        var pages: [Range<Double>] = [], top = 0.0
        while height - top > pageHeight {
            var cut = top + pageHeight
            // 切る線をまたぐものがあれば、その上まで上げる。上げた先でまたぐものがあれば、さらに上げる。
            while let blocking = spans.last(where: { $0.0 < cut && $0.1 > cut }) {
                cut = blocking.0
                if cut <= top + pageHeight * minimumFill { break }
            }
            // どうしても切れ目が無ければ、ページの高さで切る。
            if cut <= top + pageHeight * minimumFill { cut = top + pageHeight }
            pages.append(top..<cut)
            top = cut
        }
        if height > top { pages.append(top..<height) }
        return pages
    }
}
