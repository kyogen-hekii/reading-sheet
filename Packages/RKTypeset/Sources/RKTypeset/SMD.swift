import Foundation

// Sheet Markdown の行内記法（DESIGN.md §4.10）。
// 文字の数え方は Unicode スカラ値。書記素の区切りは OS の Unicode の版で変わるので使わない。

public typealias Scalars = [Unicode.Scalar]

extension Scalars {
    init(_ s: String) { self = Array(s.unicodeScalars) }
    var string: String { var u = String.UnicodeScalarView(); u.append(contentsOf: self); return String(u) }
}
extension ArraySlice where Element == Unicode.Scalar {
    var string: String { Array(self).string }
}

public struct SMDRun: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case text, math, ruby(String), cite(String) }
    public var kind: Kind
    /// 表示の文字。数式は TeX、ルビは親文字、出典の印は空。
    public var text: Scalars
    public var bold = false, underline = false, voice = false
    /// 囲みの番号（同じ囲みの続きは同じ番号）。
    public var box: Int?
}

public struct SMDText: Equatable, Sendable {
    public var runs: [SMDRun]
    /// 閉じていない記法。文字どおりに表示する。
    public var problems: [String]
    /// 装飾を外した文（原文の一致に使う）。ルビ・`$…$` はそのまま残す。
    public var quotable: String
    public var hasVoice: Bool

    /// 装飾を外した表示の文字列。`text` アンカーの `r` はこの上のスカラ値の範囲。
    public var display: Scalars { runs.flatMap(\.text) }

    private static let marks = Scalars("\\[{*_$｜《")
    private enum Mark: Equatable { case box, voice, bold, under }
    private enum Token { case text, math, ruby(Scalars), cite(String), open(Mark), close(Mark), toggle(Mark) }
    private struct Item { var token: Token; var text: Scalars; var raw: Scalars; var live = false }

    public init(_ source: String) {
        let s = Scalars(source)
        func at(_ i: Int, _ lit: String) -> Bool {
            var j = i
            for u in lit.unicodeScalars { guard j < s.count, s[j] == u else { return false }; j += 1 }
            return true
        }
        func find(_ u: Unicode.Scalar, from: Int) -> Int? { from < s.count ? s[from...].firstIndex(of: u) : nil }

        // 1. 字句に分ける
        var items: [Item] = [], buf: Scalars = [], problems: [String] = []
        func flush() { if !buf.isEmpty { items.append(Item(token: .text, text: buf, raw: buf)); buf = [] } }
        func mark(_ t: Token, _ lit: String) { flush(); items.append(Item(token: t, text: Scalars(lit), raw: Scalars(lit))) }
        var i = 0
        while i < s.count {
            if at(i, "\\[[") || at(i, "\\{{") { buf += s[(i + 1)..<(i + 3)]; i += 3 }
            // 記法に使う記号は、1 文字でもエスケープできる（貼り付けた文や声で書いた文を、そのまま出すため）
            else if s[i] == "\\", i + 1 < s.count, Self.marks.contains(s[i + 1]) { buf.append(s[i + 1]); i += 2 }
            else if at(i, "[[box:") { mark(.open(.box), "[[box:"); i += 6 }
            else if at(i, "]]") { mark(.close(.box), "]]"); i += 2 }
            else if at(i, "{{v:") { mark(.open(.voice), "{{v:"); i += 4 }
            else if at(i, "}}") { mark(.close(.voice), "}}"); i += 2 }
            else if at(i, "**") { mark(.toggle(.bold), "**"); i += 2 }
            else if at(i, "__") { mark(.toggle(.under), "__"); i += 2 }
            else if at(i, "$") {
                if let e = find("$", from: i + 1), e > i + 1 {
                    flush(); items.append(Item(token: .math, text: Array(s[(i + 1)..<e]), raw: Array(s[i...e]))); i = e + 1
                } else { problems.append("$ が閉じていない"); buf.append(s[i]); i += 1 }
            }
            else if at(i, "[^kocr://"), let e = find("]", from: i) {
                flush(); items.append(Item(token: .cite(s[(i + 2)..<e].string), text: [], raw: Array(s[i...e]))); i = e + 1
            }
            else if at(i, "｜"), let b = find("《", from: i + 1), b > i + 1, let e = find("》", from: b + 1), e > b + 1,
                    !s[(i + 1)..<e].contains("｜"), !s[(i + 1)..<e].contains("\n") {
                flush(); items.append(Item(token: .ruby(Array(s[(b + 1)..<e])), text: Array(s[(i + 1)..<b]), raw: Array(s[i...e]))); i = e + 1
            }
            else { buf.append(s[i]); i += 1 }
        }
        flush()

        // 2. 開きと閉じを組にする（交差したら、内側の開きは記法とみなさない）
        var stack: [(Mark, Int)] = []
        for n in items.indices {
            switch items[n].token {
            case .open(let m): stack.append((m, n))
            case .toggle(let m) where !stack.contains(where: { $0.0 == m }): stack.append((m, n))
            case .close(let m), .toggle(let m):
                if let p = stack.lastIndex(where: { $0.0 == m }) {
                    items[stack[p].1].live = true; items[n].live = true
                    for o in stack[(p + 1)...] { problems.append("「\(items[o.1].text.string)」が閉じていない") }
                    stack.removeSubrange(p...)
                }
            default: break
            }
        }
        for o in stack { problems.append("「\(items[o.1].text.string)」が閉じていない") }

        // 3. 装飾の付いた並びにする
        var runs: [SMDRun] = [], quote: Scalars = [], voiceSeen = false
        var bold = false, under = false, voice = 0, boxes: [Int] = [], nextBox = 0
        func emit(_ k: SMDRun.Kind, _ t: Scalars) {
            let r = SMDRun(kind: k, text: t, bold: bold, underline: under, voice: voice > 0, box: boxes.last)
            if k == .text, var l = runs.last, l.kind == .text, l.bold == r.bold, l.underline == r.underline, l.voice == r.voice, l.box == r.box {
                l.text += t; runs[runs.count - 1] = l
            } else { runs.append(r) }
        }
        for it in items {
            switch it.token {
            case .text: emit(.text, it.text); quote += it.text
            case .math: emit(.math, it.text); quote += it.raw
            case .ruby(let r): emit(.ruby(r.string), it.text); quote += it.raw
            case .cite(let u): emit(.cite(u), [])
            case .open, .close, .toggle:
                guard it.live else { emit(.text, it.text); quote += it.text; continue }
                switch it.token {
                case .open(.box): boxes.append(nextBox); nextBox += 1
                case .close(.box): boxes.removeLast()
                case .open(.voice): voice += 1; voiceSeen = true
                case .close(.voice): voice -= 1
                case .toggle(.bold): bold.toggle()
                case .toggle(.under): under.toggle()
                default: break
                }
            }
        }
        self.runs = runs; self.problems = problems; self.quotable = quote.string; self.hasVoice = voiceSeen
    }

    /// 例題の問題文で、枠で囲む語（`key_marks`）に囲みを付ける。見つからなかった語を返す。
    mutating func box(_ marks: [String]) -> [String] {
        var missing: [String] = []
        var next = (runs.compactMap(\.box).max() ?? -1) + 1
        for m in marks {
            let key = Scalars(m)
            var hit = false
            for n in runs.indices where runs[n].kind == .text && runs[n].box == nil {
                guard let at = find(key, in: runs[n].text) else { continue }
                let r = runs[n]
                func part(_ range: Range<Int>, _ box: Int?) -> [SMDRun] {
                    if range.isEmpty { return [] }
                    var p = r; p.text = Array(r.text[range]); p.box = box; return [p]
                }
                runs.replaceSubrange(n...n, with: part(0..<at, nil) + part(at..<(at + key.count), next) + part((at + key.count)..<r.text.count, nil))
                next += 1; hit = true
                break
            }
            if !hit { missing.append(m) }
        }
        return missing
    }
}

/// スカラ値の並びの中の、最初の一致。
func find(_ key: Scalars, in text: Scalars, from: Int = 0) -> Int? {
    guard !key.isEmpty, text.count >= key.count, from <= text.count - key.count else { return nil }
    let first = key[0]
    for i in from...(text.count - key.count) where text[i] == first {
        if text[i..<(i + key.count)].elementsEqual(key) { return i }
    }
    return nil
}

/// 原文の一致（§6.8 の手順 3）: 改行を除き、続いた半角の空白を 1 つにし、前後の空白を落とす。文字の正規化はしない。
func quoteNormalized(_ s: String) -> Scalars {
    var out: Scalars = []
    for u in s.unicodeScalars where u != "\n" && u != "\r" {
        if u == " ", out.last == " " { continue }
        out.append(u)
    }
    let blank: (Unicode.Scalar) -> Bool = { $0 == " " || $0 == "\t" || $0 == "\u{3000}" }
    while let l = out.last, blank(l) { out.removeLast() }
    return Array(out.drop(while: blank))
}
