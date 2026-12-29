import Foundation

public struct MathSize: Equatable, Sendable {
    public var width: Double, ascent: Double, descent: Double
    public init(width: Double, ascent: Double, descent: Double) { self.width = width; self.ascent = ascent; self.descent = descent }
}

/// 文字と数式の寸法を答えるもの。レイアウトはこれだけを通して寸法を知る。
/// 端末では Core Text と SwiftMath で実装する。同じ書体・同じ大きさには、いつも同じ値を返すこと。
public protocol TextMetrics: Sendable {
    /// 1 文字（結合文字を含むひとまとまり）の送り幅。
    func advance(_ cluster: ArraySlice<Unicode.Scalar>, font: Styles.Font) -> Double
    func ascent(_ font: Styles.Font) -> Double
    func descent(_ font: Styles.Font) -> Double
    func math(_ tex: String, font: Styles.Font) -> MathSize
}

/// 書体を使わない決まった寸法。全角 1em・半角は文字の種類ごとの固定値。Linux でのテストと既定に使う。
public struct FixedMetrics: TextMetrics {
    public init() {}
    public func ascent(_ font: Styles.Font) -> Double { snap(font.size * 0.88) }
    public func descent(_ font: Styles.Font) -> Double { snap(font.size * 0.12) }

    public func advance(_ cluster: ArraySlice<Unicode.Scalar>, font: Styles.Font) -> Double {
        guard let u = cluster.first else { return 0 }
        return snap(Self.em(u) * font.size)
    }

    static func em(_ u: Unicode.Scalar) -> Double {
        switch u.value {
        case 0..<0x20: return 0
        case 0x20: return 0.3
        case 0x21...0x7E:
            switch Character(u) {
            case "i", "j", "l", "I", ".", ",", ":", ";", "'", "|", "!": return 0.3
            case "f", "r", "t", "(", ")", "[", "]", "{", "}", "/", "\\", "-", "\"", "`": return 0.38
            case "m", "w", "M", "W", "@", "%": return 0.85
            case "A"..."Z", "&": return 0.68
            case "+", "=", "<", ">", "~": return 0.6
            default: return 0.52
            }
        case 0xA0...0x2FF, 0x370...0x52F: return 0.55
        case 0xFF61...0xFF9F: return 0.5
        case 0x200B...0x200D: return 0
        case 0x2010...0x2013, 0x2018...0x201D: return 0.5
        default: return 1
        }
    }

    public func math(_ tex: String, font: Styles.Font) -> MathSize {
        var p = TeXSizer(s: Scalars(tex), size: font.size)
        let m = p.group(until: nil, depth: 0)
        return MathSize(width: snap(m.width), ascent: snap(max(m.ascent, font.size * 0.88)), descent: snap(max(m.descent, font.size * 0.12)))
    }
}

/// TeX の部分集合のおおよその大きさ（分数・根号・添字・主な記号）。描画はしない。
private struct TeXSizer {
    let s: Scalars
    let size: Double
    var i = 0

    static let functions: Set<String> = ["log", "ln", "sin", "cos", "tan", "exp", "lim", "max", "min"]
    static let relations: Set<String> = ["times", "cdot", "pm", "mp", "div", "leq", "geq", "neq", "le", "ge", "ne", "approx", "equiv", "propto",
                                         "sim", "to", "rightarrow", "leftarrow", "Rightarrow", "Leftarrow", "rightleftharpoons", "in"]
    static let spaces: [String: Double] = [",": 0.17, ":": 0.22, ";": 0.28, " ": 0.3, "!": -0.17, "quad": 1, "qquad": 2]

    mutating func group(until end: Unicode.Scalar?, depth: Int) -> MathSize {
        var out = MathSize(width: 0, ascent: 0, descent: 0)
        while i < s.count {
            if s[i] == end { i += 1; break }
            var a = atom(depth: depth)
            var sub: MathSize?, sup: MathSize?
            while i < s.count, s[i] == "_" || s[i] == "^" {
                let up = s[i] == "^"; i += 1
                let m = atom(depth: depth)
                let k = MathSize(width: m.width * 0.7, ascent: m.ascent * 0.7, descent: m.descent * 0.7)
                if up { sup = k } else { sub = k }
            }
            if sub != nil || sup != nil {
                a.width += max(sub?.width ?? 0, sup?.width ?? 0) + 0.05 * size
                if let sup { a.ascent = max(a.ascent, 0.4 * size + sup.ascent) }
                if let sub { a.descent = max(a.descent, 0.2 * size + sub.descent) }
            }
            out.width += a.width; out.ascent = max(out.ascent, a.ascent); out.descent = max(out.descent, a.descent)
        }
        return out
    }

    private func plain(_ em: Double) -> MathSize { MathSize(width: em * size, ascent: 0.75 * size, descent: 0.12 * size) }

    private mutating func atom(depth: Int) -> MathSize {
        guard i < s.count, depth < 32 else { i = s.count; return plain(0) }
        let u = s[i]; i += 1
        switch u {
        case "{": return group(until: "}", depth: depth + 1)
        case " ", "}", "&": return plain(0)
        case "=", "<", ">", "+", "-", "−", "＝": return plain(1.1)
        case "\\":
            guard i < s.count else { return plain(0) }
            var name = ""
            while i < s.count, s[i].isASCII, Character(s[i]).isLetter { name.unicodeScalars.append(s[i]); i += 1 }
            if name.isEmpty { name = String(s[i]); i += 1 }
            switch name {
            case "frac", "dfrac", "tfrac":
                let n = atom(depth: depth + 1), d = atom(depth: depth + 1)
                return MathSize(width: max(n.width, d.width) + 0.24 * size, ascent: 0.35 * size + n.ascent + n.descent, descent: d.ascent + d.descent - 0.15 * size)
            case "sqrt":
                let m = atom(depth: depth + 1)
                return MathSize(width: m.width + 0.65 * size, ascent: m.ascent + 0.15 * size, descent: m.descent)
            case "text", "mathrm", "mathbf", "mathit", "rm": return i < s.count && s[i] == "{" ? atom(depth: depth + 1) : plain(0)
            case "left", "right", "displaystyle", "limits": return plain(0)
            default:
                if let w = Self.spaces[name] { return plain(w) }
                if Self.functions.contains(name) { return plain(0.5 * Double(name.count) + 0.17) }
                return plain(Self.relations.contains(name) ? 1.2 : 0.58)
            }
        default: return plain(FixedMetrics.em(u))
        }
    }
}
