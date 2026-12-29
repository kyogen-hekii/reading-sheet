import Foundation

/// 数式（TeX の部分集合）の、1 行の簡易表示。
///
/// 本来は SwiftMath（U-15）で組む。それを入れるまでの間も式が読めるように、添字・分数・記号だけを文字で並べる。
/// 寸法を答える側（`TextMetrics.math`）と描く側が、必ず同じ並びを使う。
public enum MathText {
    public struct Run: Equatable, Sendable {
        public var text: String
        /// 1 = 上付き、-1 = 下付き
        public var level: Int
        public init(_ text: String, level: Int = 0) { self.text = text; self.level = level }
    }
    /// 添字の大きさと、ずらす量（文字の大きさに対する比）
    public static let scriptScale = 0.7
    public static let superShift = 0.36
    public static let subShift = -0.18

    private static let symbols: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ε", "varepsilon": "ε", "theta": "θ", "lambda": "λ", "mu": "μ", "nu": "ν",
        "pi": "π", "rho": "ρ", "sigma": "σ", "tau": "τ", "phi": "φ", "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω", "eta": "η", "kappa": "κ",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Pi": "Π", "Sigma": "Σ", "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
        "times": "×", "cdot": "·", "div": "÷", "pm": "±", "mp": "∓", "leq": "≤", "le": "≤", "geq": "≥", "ge": "≥", "neq": "≠", "ne": "≠",
        "approx": "≈", "fallingdotseq": "≒", "equiv": "≡", "propto": "∝", "infty": "∞", "to": "→", "rightarrow": "→", "leftarrow": "←",
        "rightleftharpoons": "⇌", "leftrightarrow": "↔", "Rightarrow": "⇒", "therefore": "∴", "because": "∵", "sum": "Σ", "prod": "Π", "int": "∫",
        "partial": "∂", "nabla": "∇", "in": "∈", "circ": "°", "degree": "°", "ldots": "…", "cdots": "…", "dots": "…", "prime": "′", "angle": "∠",
        "log": "log", "ln": "ln", "sin": "sin", "cos": "cos", "tan": "tan", "exp": "exp", "lim": "lim", "max": "max", "min": "min",
        "{": "{", "}": "}", "%": "%", ",": " ", ";": " ", ":": " ", " ": " ", "!": "", "quad": "  ", "qquad": "    ", "left": "", "right": "", "displaystyle": "", "mid": "|",
    ]

    public static func runs(_ tex: String) -> [Run] {
        var p = Parser(s: Array(tex))
        var out: [Run] = []
        for r in p.group(level: 0, depth: 0) where !r.text.isEmpty {
            if out.last?.level == r.level { out[out.count - 1].text += r.text } else { out.append(r) }
        }
        return out
    }

    private struct Parser {
        var s: [Character]
        var i = 0

        /// 閉じ括弧か終わりまで。
        mutating func group(level: Int, depth: Int) -> [Run] {
            var out: [Run] = []
            while i < s.count {
                let c = s[i]
                switch c {
                case "}": i += 1; if depth > 0 { return out }
                case "{": i += 1; out += group(level: level, depth: depth + 1)
                // 添字の中の添字は、1 段目と同じ高さに並べる。
                case "^": i += 1; out += argument(level: level == 0 ? 1 : level, depth: depth)
                case "_": i += 1; out += argument(level: level == 0 ? -1 : level, depth: depth)
                case "\\": out += command(level: level, depth: depth)
                case "$", " ": i += 1
                case "-": i += 1; out.append(Run("−", level: level))
                case "&": i += 1
                default: i += 1; out.append(Run(String(c), level: level))
                }
            }
            return out
        }

        private mutating func argument(level: Int, depth: Int) -> [Run] {
            while i < s.count, s[i] == " " { i += 1 }
            guard i < s.count else { return [] }
            if s[i] == "{" { i += 1; return group(level: level, depth: depth + 1) }
            if s[i] == "\\" { return command(level: level, depth: depth) }
            i += 1
            return [Run(s[i - 1] == "-" ? "−" : String(s[i - 1]), level: level)]
        }

        private mutating func command(level: Int, depth: Int) -> [Run] {
            i += 1
            guard i < s.count else { return [] }
            var name = ""
            if s[i].isLetter && s[i].isASCII { while i < s.count, s[i].isLetter, s[i].isASCII { name.append(s[i]); i += 1 } } else { name = String(s[i]); i += 1 }
            func wrapped(_ r: [Run]) -> [Run] {
                r.map(\.text).joined().count > 1 ? [Run("(", level: level)] + r + [Run(")", level: level)] : r
            }
            switch name {
            case "frac", "dfrac", "tfrac":
                let a = argument(level: level, depth: depth), b = argument(level: level, depth: depth)
                return wrapped(a) + [Run("/", level: level)] + wrapped(b)
            case "sqrt": return [Run("√", level: level)] + wrapped(argument(level: level, depth: depth))
            case "text", "mathrm", "mathbf", "mathit", "textbf", "operatorname", "rm":
                while i < s.count, s[i] == " " { i += 1 }
                guard i < s.count, s[i] == "{" else { return [] }
                // 文の中の空白は残す。
                if let end = s[i...].firstIndex(of: "}"), !s[(i + 1)..<end].contains(where: { "{\\^_".contains($0) }) {
                    defer { i = end + 1 }
                    return [Run(String(s[(i + 1)..<end]), level: level)]
                }
                return argument(level: level, depth: depth)
            case "bar", "overline", "vec", "hat", "dot":
                let mark = ["bar": "\u{0305}", "overline": "\u{0305}", "vec": "\u{20D7}", "hat": "\u{0302}", "dot": "\u{0307}"][name]!
                return argument(level: level, depth: depth).map { Run($0.text.map { String($0) + mark }.joined(), level: $0.level) }
            default: return [Run(MathText.symbols[name] ?? name, level: level)]
            }
        }
    }
}
