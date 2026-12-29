import Foundation

/// 縦に積む段。図の横に文を流すための切り欠き（`floats`）を持つ。
struct Flow {
    let x: Double, width: Double
    var y: Double
    var floats: [(left: Bool, rect: Rect)] = []

    /// 高さ h の行を y に置くときに使える横の範囲。
    func slot(_ y: Double, _ h: Double) -> (x: Double, w: Double) {
        var l = x, r = x + width
        for f in floats where f.rect.y < y + h && f.rect.maxY > y {
            if f.left { l = max(l, f.rect.maxX) } else { r = min(r, f.rect.x) }
        }
        return (l, max(0, r - l))
    }
    /// y より下で、最初に終わる切り欠きの下端。
    func nextEdge(below y: Double) -> Double? { floats.map(\.rect.maxY).filter { $0 > y }.min() }
    mutating func clear() { for f in floats { y = max(y, f.rect.maxY) }; floats = [] }
}

enum Kinsoku {
    /// 行頭に置かない文字。
    static let noStart = Set("、。，．・：；？！゛゜ヽヾゝゞ々ー〉》」』】〕〗〙）］｝〟’”ぁぃぅぇぉっゃゅょゎゕゖァィゥェォッャュョヮヵヶ‐゠–〜～…‥,.!?:;)]}%％℃°′″".unicodeScalars)
    /// 行末に置かない文字。
    static let noEnd = Set("〈《「『【〔〖〘（［｛〝‘“([{＄￥$¥№".unicodeScalars)
    /// 続いたときに分けない文字。
    static let pairs = Set("…‥—―─".unicodeScalars)

    static func isWord(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0xC0...0x24F, 0x370...0x52F: true
        default: "'’-_./%+".unicodeScalars.contains(u)
        }
    }
    static func isCombining(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0x300...0x36F, 0x3099...0x309A, 0x20D0...0x20FF, 0xFE00...0xFE0F, 0x200D, 0xFF9E...0xFF9F, 0x1F3FB...0x1F3FF, 0xE0100...0xE01EF: true
        default: false
        }
    }
    static func canBreak(_ a: Unicode.Scalar, _ b: Unicode.Scalar) -> Bool {
        // 空白は前の行に付ける。前で切ると、空白を捨てた次の行の頭に禁則の文字が来うる。
        if b == " " || noStart.contains(b) || noEnd.contains(a) { return false }
        if a == " " { return true }
        if pairs.contains(a) && a == b { return false }
        return !(isWord(a) && isWord(b))
    }
}

/// 行に並べる最小の単位（1 文字、数式 1 つ、ルビの付いた語 1 つ、出典の印 1 つ）。
struct Atom {
    var run: Int
    var text: Scalars
    var start: Int, end: Int
    var width: Double, ascent: Double, descent: Double
    var padL = 0.0, padR = 0.0
    var first: Unicode.Scalar, last: Unicode.Scalar
    var isSpace = false, isNewline = false
    /// この前で行を分けてよいか。
    var breakable = false
    /// ルビの付いた語の中の文字の位置。
    var inner: [(x: Double, start: Int)] = []
    var total: Double { padL + width + padR }
}

struct LineBreaker {
    let styles: Styles
    let metrics: any TextMetrics

    func citeFont(_ f: Styles.Font) -> Styles.Font { var g = f; g.size = snap(f.size * styles.text.citeScale); return g }

    func atoms(_ t: SMDText, _ font: Styles.Font, base: Int, columnWidth: Double) -> [Atom] {
        var out: [Atom] = []
        let asc = metrics.ascent(font), desc = metrics.descent(font)
        var pos = base
        func clusters(_ s: Scalars) -> [Range<Int>] {
            var r: [Range<Int>] = [], i = 0
            while i < s.count {
                var j = i + 1
                while j < s.count, Kinsoku.isCombining(s[j]) || s[j - 1].value == 0x200D { j += 1 }
                r.append(i..<j); i = j
            }
            return r
        }
        for (n, r) in t.runs.enumerated() {
            var f = font; if r.bold { f.bold = true }
            switch r.kind {
            case .text:
                for c in clusters(r.text) {
                    let u = r.text[c.lowerBound]
                    out.append(Atom(run: n, text: Array(r.text[c]), start: pos + c.lowerBound, end: pos + c.upperBound, width: u == "\n" ? 0 : metrics.advance(r.text[c], font: f),
                                    ascent: asc, descent: desc, first: u, last: u, isSpace: u == " ", isNewline: u == "\n"))
                }
            case .math:
                let m = metrics.math(r.text.string, font: f)
                out.append(Atom(run: n, text: r.text, start: pos, end: pos + r.text.count, width: m.width, ascent: m.ascent, descent: m.descent, first: "数", last: "数"))
            case .ruby(let note):
                var rf = f; rf.size = snap(f.size * styles.text.rubyScale)
                let rs = Scalars(note)
                let rubyWidth = clusters(rs).reduce(0) { $0 + metrics.advance(rs[$1], font: rf) }
                let cs = clusters(r.text), widths = cs.map { metrics.advance(r.text[$0], font: f) }
                let baseWidth = widths.reduce(0, +), w = max(baseWidth, rubyWidth)
                let gap = snap((w - baseWidth) / Double(cs.count))
                var x = snap(gap / 2), inner: [(x: Double, start: Int)] = []
                for (c, cw) in zip(cs, widths) { inner.append((x, pos + c.lowerBound)); x += cw + gap }
                out.append(Atom(run: n, text: r.text, start: pos, end: pos + r.text.count, width: w, ascent: asc, descent: desc,
                                first: r.text[0], last: r.text[r.text.count - 1], inner: inner))
            case .cite:
                out.append(Atom(run: n, text: ["※"], start: pos, end: pos, width: metrics.advance(Scalars("※")[...], font: citeFont(f)), ascent: asc, descent: desc, first: "、", last: "数"))
            }
            pos += r.text.count
        }
        // 囲みの内側の余白と、囲みの中で分けないための印
        var i = 0
        while i < out.count {
            guard let b = t.runs[out[i].run].box else { i += 1; continue }
            var j = i
            while j + 1 < out.count, t.runs[out[j + 1].run].box == b { j += 1 }
            out[i].padL = styles.frame.word.padX + styles.frame.word.line
            out[j].padR = styles.frame.word.padX + styles.frame.word.line
            i = j + 1
        }
        i = 0
        while i < out.count {
            var j = i
            let b = t.runs[out[i].run].box
            if b != nil { while j + 1 < out.count, t.runs[out[j + 1].run].box == b { j += 1 } }
            if i > 0 { out[i].breakable = Kinsoku.canBreak(out[i - 1].last, out[i].first) }
            if j > i {
                let whole = out[i...j].reduce(0) { $0 + $1.total } <= columnWidth
                for k in (i + 1)...j { out[k].breakable = !whole && Kinsoku.canBreak(out[k - 1].last, out[k].first) }
            }
            i = j + 1
        }
        return out
    }

    /// 行に分けて、`flow` の今の位置から下に置く。`hang` は 2 行目以降も含めた左の字下げ。
    func place(_ t: SMDText, font: Styles.Font, base: Int, flow: inout Flow, hang: Double = 0, align: Align = .left,
               maxLines: Int = .max) -> (lines: [TextLine], shapes: [Shape]) {
        let atoms = atoms(t, font, base: base, columnWidth: flow.width - hang)
        var lines: [TextLine] = [], shapes: [Shape] = []
        let nominal = snap(font.size * font.leading)
        let minWidth = min(flow.width - hang, snap(styles.figure.minWrapChars * font.size))
        var i = 0
        while i < atoms.count {
            if lines.count == maxLines { break }

            var h = nominal, slot = (x: 0.0, w: 0.0), end = i, next = i
            for _ in 0..<3 {
                slot = flow.slot(flow.y, h)
                while slot.w - hang < minWidth, let y = flow.nextEdge(below: flow.y) { flow.y = y; slot = flow.slot(y, h) }
                (end, next) = cut(atoms, from: i, width: slot.w - hang)
                let need = snap((atoms[i..<max(end, i)].map(\.ascent).max() ?? 0) + (atoms[i..<max(end, i)].map(\.descent).max() ?? 0) + font.size * 0.25)
                if need <= h { break }
                h = need
            }

            var stop = end
            while stop > i, atoms[stop - 1].isSpace { stop -= 1 }
            let used = atoms[i..<stop].reduce(0) { $0 + $1.total }
            let asc = atoms[i..<stop].map(\.ascent).max() ?? metrics.ascent(font), desc = atoms[i..<stop].map(\.descent).max() ?? metrics.descent(font)
            let baseline = snap(flow.y + (h - asc - desc) / 2 + asc)
            var x = slot.x + hang
            if align == .center { x += snap(max(0, slot.w - hang - used) / 2) }
            let from = i < atoms.count ? atoms[i].start : base
            // 改行・行末の空白も、その行の範囲に入れる
            let to = next > i ? atoms[next - 1].end : from
            var line = TextLine(frame: Rect(x, flow.y, used, h), baseline: baseline, start: from, end: to, runs: [])
            append(atoms[i..<stop], t, font, x, baseline, &line, &shapes)
            lines.append(line)
            flow.y += h
            i = next
        }
        return (lines, shapes)
    }

    enum Align { case left, center }

    /// 幅に入る所までの切れ目。`end` は行の中身の終わり、`next` は次の行の始まり（改行の文字は行の中身に入れない）。
    private func cut(_ a: [Atom], from i: Int, width: Double) -> (end: Int, next: Int) {
        var w = 0.0, j = i, last = -1
        while j < a.count {
            if a[j].isNewline { return (j, j + 1) }
            if j > i, a[j].breakable { last = j }
            if w + a[j].total > width, !a[j].isSpace {
                var e = last > i ? last : max(j, i + 1)
                // 続く空白は、必ずこの行に付ける（どの行にも属さない文字を作らない）
                while e < a.count, a[e].isSpace { e += 1 }
                return (e, e)
            }
            w += a[j].total; j += 1
        }
        return (j, j)
    }

    private func append(_ atoms: ArraySlice<Atom>, _ t: SMDText, _ font: Styles.Font, _ left: Double, _ baseline: Double, _ line: inout TextLine, _ shapes: inout [Shape]) {
        var x = left
        var boxFrom: (id: Int, x: Double, over: Double)?, underFrom: Double?
        let asc = metrics.ascent(font), desc = metrics.descent(font), word = styles.frame.word
        func closeBox(_ at: Double) {
            guard let b = boxFrom else { return }
            shapes.append(Shape(kind: .word, bid: nil, rect: Rect(b.x, baseline - asc - word.padY - b.over, at - b.x, asc + desc + 2 * word.padY + b.over), points: [], line: word.line))
            boxFrom = nil
        }
        func closeUnder(_ at: Double) {
            guard let u = underFrom else { return }
            let y = snap(baseline + desc + 1)
            shapes.append(Shape(kind: .underline, bid: nil, rect: Rect(u, y, at - u, 0), points: [Point(u, y), Point(at, y)], line: word.line))
            underFrom = nil
        }
        for a in atoms {
            let r = t.runs[a.run]
            if boxFrom?.id != r.box { closeBox(x); if let b = r.box { boxFrom = (b, x, 0) } }
            // ルビのある囲みは、枠をルビの上まで広げる
            if case .ruby = r.kind, boxFrom != nil { boxFrom!.over = snap(font.size * styles.text.rubyScale) }
            if r.underline { if underFrom == nil { underFrom = x } } else { closeUnder(x) }
            x += a.padL
            let isText = r.kind == .text
            if isText, let n = line.runs.indices.last, line.runs[n].kind == .text, line.runs[n].end == a.start, line.runs[n].note == nil,
               line.runs[n].bold == (font.bold || r.bold), line.runs[n].underline == r.underline, line.runs[n].voice == r.voice, a.padL == 0,
               line.runs[n].x + line.runs[n].width == x {
                line.runs[n].offsets.append(x - line.runs[n].x); line.runs[n].starts.append(a.start)
                line.runs[n].width += a.width; line.runs[n].end = a.end
                line.runs[n].text += a.text.string
            } else {
                var kind = GlyphRun.Kind.text, note: String?, size = font.size, y = baseline
                var offsets = [0.0], starts = [a.start]
                switch r.kind {
                case .text: break
                case .math: kind = .math; offsets = []; starts = []
                case .ruby(let n): kind = .ruby; note = n; offsets = a.inner.map(\.x); starts = a.inner.map(\.start)
                case .cite(let u): kind = .cite; note = u; size = citeFont(font).size; y = snap(baseline - asc * 0.45); offsets = []; starts = []
                }
                line.runs.append(GlyphRun(kind: kind, text: a.text.string, note: note, start: a.start, end: a.end, x: x, y: y, width: a.width, size: size,
                                          bold: font.bold || r.bold, underline: r.underline, voice: r.voice, offsets: offsets, starts: starts))
            }
            x += a.width + a.padR
        }
        closeBox(x); closeUnder(x)
    }
}
