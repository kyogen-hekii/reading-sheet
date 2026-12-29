import Foundation

/// 索引に入れる 1 語。日本語は 2 文字ずつ、英数字は単語ごと。
struct Gram {
    var text: String
    /// ならした文字列の中の範囲
    var range: Range<Int>
}

/// 文を索引の語に分ける（§5.10）。
///
/// 漢字・かなの続きは、1 文字ずつずらした 2 文字の組にする。最後の 1 文字は単独でも入れる:
///
///     蒸気圧 → 蒸気 気圧 圧
///
/// こうすると、語の並びの k 番目が必ず k 文字目から始まる。2 文字以上の検索は「続いた語の並び」、1 文字の検索は
/// 「語の先頭の一致」で引けて、どちらも部分文字列の検索と同じ結果になる。
///
/// 切り分けはここで済ませ、FTS5 には空白で並べて渡す。FTS5 の分かち書き器は組み込みの `ascii`（空白と ASCII の記号だけで
/// 区切り、ほかの文字には触らない）を使う。`unicode61` は、SQLite の版が持つ Unicode の表で記号かどうかを決めるので、
/// ここでの切り分けと食い違うことがある。
enum Grams {
    private enum Script { case cjk, word, separator }

    static func split(_ text: FoldedText) -> [Gram] {
        runs(text.scalars, in: 0..<text.scalars.count).flatMap { grams(text.scalars, $0) }
    }

    private typealias Run = (script: Script, range: Range<Int>)

    /// 同じ種類の文字の続き。記号と空白は落とす。
    private static func runs(_ s: [Unicode.Scalar], in bounds: Range<Int>) -> [Run] {
        var out: [Run] = []
        var start = bounds.lowerBound
        while start < bounds.upperBound {
            let script = script(of: s[start])
            var end = start + 1
            while end < bounds.upperBound, self.script(of: s[end]) == script { end += 1 }
            if script != .separator { out.append((script, start..<end)) }
            start = end
        }
        return out
    }

    private static func grams(_ s: [Unicode.Scalar], _ run: Run) -> [Gram] {
        guard run.script == .cjk else { return [Gram(text: string(s[run.range]), range: run.range)] }
        return run.range.map { i in
            let range = i..<min(i + 2, run.range.upperBound)
            return Gram(text: string(s[range]), range: range)
        }
    }

    private static func string(_ s: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: s)
        return String(view)
    }

    private static func script(of s: Unicode.Scalar) -> Script {
        switch s.value {
        case 0x30...0x39, 0x61...0x7A: return .word
        case 0..<0x80: return .separator
        case 0x3005...0x3007, 0x3031...0x3035, 0x3041...0x3096, 0x309D...0x309F, 0x30A1...0x30FA, 0x30FC...0x30FF, 0x31F0...0x31FF,
            0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7A3:
            return .cjk
        default: break
        }
        if s.properties.isIdeographic { return .cjk }
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber,
            .otherNumber:
            return .word
        default: return .separator
        }
    }

    // MARK: 検索語

    /// 続いて現れなければならない語の並び。
    struct Phrase: Equatable {
        var grams: [String]
        /// 最後の語は先頭が合えばよい（英数字の打ちかけと、日本語の 1 文字）。
        var lastIsPrefix: Bool

        /// FTS5 の検索式。中身は文字と数字だけなので、引用符のエスケープは要らない。
        var expression: String { "\"" + grams.joined(separator: " ") + "\"" + (lastIsPrefix ? " *" : "") }
    }

    /// 検索の文を、空白で区切った語ごとの並びにする。語の中の記号は無視する（「圧力、限界」は「圧力。限界」にも当たる）。
    static func phrases(of query: String) -> [Phrase] {
        let text = FoldedText(query)
        return text.scalars.indices.split(whereSeparator: { text.scalars[$0].properties.isWhitespace }).compactMap { term in
            let runs = runs(text.scalars, in: term.startIndex..<term.endIndex)
            guard let last = runs.last else { return nil }
            var grams = runs.flatMap { self.grams(text.scalars, $0) }.map(\.text)
            // 本文ではこの後ろに文字が続くかもしれないので、2 文字以上の続きの最後の 1 文字は条件に入れない。
            let isLongCJK = last.script == .cjk && last.range.count > 1
            if isLongCJK { grams.removeLast() }
            return Phrase(grams: grams, lastIsPrefix: !isLongCJK)
        }
    }

    /// 並びが当たった場所（ならした文字列の中の範囲）。FTS5 の一致と同じ規則で探す。
    static func matches(of phrase: Phrase, in grams: [Gram]) -> [Range<Int>] {
        let count = phrase.grams.count
        guard count > 0, grams.count >= count else { return [] }
        var out: [Range<Int>] = []
        for i in 0...(grams.count - count) {
            let hit = (0..<count).allSatisfy { j in
                let want = phrase.grams[j], have = grams[i + j].text
                return j == count - 1 && phrase.lastIsPrefix ? have.hasScalarPrefix(want) : have == want
            }
            if hit {
                let start = grams[i + count - 1].range.lowerBound
                out.append(grams[i].range.lowerBound..<(start + phrase.grams[count - 1].unicodeScalars.count))
            }
        }
        return out
    }
}

extension String {
    /// 書記素ではなくスカラ値で比べる前方一致。
    fileprivate func hasScalarPrefix(_ prefix: String) -> Bool { utf8.starts(with: prefix.utf8) }
}
