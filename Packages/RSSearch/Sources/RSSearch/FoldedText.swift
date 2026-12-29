import Foundation

/// 検索のために字形の違いをならした文字列。元の文字列のどこから来たかを、文字ごとに持つ。
///
/// 全角と半角、大文字と小文字、半角カナの濁点、異体字セレクタの違いを無くす。ひらがなとカタカナは区別する。
/// 位置はすべて Unicode スカラ値で数える。`text` アンカーの `r`（装飾を外した表示の文字列の上の番号）と同じ数え方なので、
/// 印刷層の本文を索引に入れたときの `SearchHit.ranges` は、そのまま `r` に使える。
struct FoldedText {
    private(set) var scalars: [Unicode.Scalar] = []
    /// `scalars[i]` の元の範囲
    private(set) var origins: [Range<Int>] = []

    init(_ text: String) {
        let source = Array(text.unicodeScalars)
        scalars.reserveCapacity(source.count)
        origins.reserveCapacity(source.count)
        var i = 0
        while i < source.count {
            // 後ろに付く濁点や結合文字は、前の文字と合わせてならす。書記素の区切りは OS の Unicode の版で変わるので使わない。
            var end = i + 1
            while end < source.count, Self.isMark(source[end]) { end += 1 }
            if end == i + 1, let simple = Self.simpleFold(source[i]) {
                scalars.append(simple)
                origins.append(i..<end)
            } else {
                var group = String.UnicodeScalarView()
                group.append(contentsOf: source[i..<end].lazy.filter { !$0.properties.isVariationSelector })
                // Linux の Foundation は、互換分解した濁点（半角カナの「ｶﾞ」など）を合成しないまま返すので、もう一度合成する。
                let folded = String(group).precomposedStringWithCompatibilityMapping.lowercased().precomposedStringWithCanonicalMapping
                for scalar in folded.unicodeScalars {
                    scalars.append(scalar)
                    origins.append(i..<end)
                }
            }
            i = end
        }
    }

    /// ならした後の範囲を、元の文字列の範囲に戻す。
    func origin(of range: Range<Int>) -> Range<Int> {
        origins[range.lowerBound].lowerBound..<origins[range.upperBound - 1].upperBound
    }

    private static func isMark(_ s: Unicode.Scalar) -> Bool {
        if s.value < 0x300 { return false }
        if s.value == 0xFF9E || s.value == 0xFF9F { return true }
        switch s.value {
        case 0x3041...0x3096, 0x30A1...0x30FC, 0x4E00...0x9FFF: return false
        default: break
        }
        switch s.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }

    /// よく出る文字の近道。本文のほとんどはここで済む。
    private static func simpleFold(_ s: Unicode.Scalar) -> Unicode.Scalar? {
        switch s.value {
        case 0x41...0x5A: return Unicode.Scalar(s.value + 0x20)
        case 0..<0x80, 0x3001...0x3002, 0x3041...0x3096, 0x30A1...0x30FE, 0x4E00...0x9FFF: return s
        case 0xFF21...0xFF3A: return Unicode.Scalar(s.value - 0xFF21 + 0x61)
        case 0xFF01...0xFF5E: return Unicode.Scalar(s.value - 0xFF01 + 0x21)
        default: return nil
        }
    }
}
