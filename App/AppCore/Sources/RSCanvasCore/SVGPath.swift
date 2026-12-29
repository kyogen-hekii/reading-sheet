import Foundation
import RSFormat

/// SVG のパス文字列（§4.6 の `mask`、§4.7 の `fill`）。使うのは M・L・H・V・C・Q・Z と、その小文字だけ。
public enum SVGPath {
    public enum Element: Equatable, Sendable {
        case move(Point2D), line(Point2D), quad(Point2D, Point2D), curve(Point2D, Point2D, Point2D), close
    }

    public static func format(_ elements: [Element]) -> String {
        func n(_ v: Double) -> String {
            let r = (v * 1000).rounded() / 1000
            return r == r.rounded() && abs(r) < 1e15 ? String(Int64(r)) : String(r)
        }
        func p(_ p: Point2D) -> String { n(p.x) + " " + n(p.y) }
        return elements.map { e in
            switch e {
            case .move(let a): "M" + p(a)
            case .line(let a): "L" + p(a)
            case .quad(let c, let a): "Q" + p(c) + " " + p(a)
            case .curve(let c, let d, let a): "C" + p(c) + " " + p(d) + " " + p(a)
            case .close: "Z"
            }
        }.joined()
    }

    /// 読めない命令に当たったら nil。壊れたマスクで、見えるはずの線を隠さないため。
    public static func parse(_ text: String) -> [Element]? {
        var out: [Element] = [], at = Point2D.zero, start = Point2D.zero
        let s = Array(text.utf8)
        var i = 0
        func skip() { while i < s.count, s[i] == 0x20 || s[i] == 0x2C || (0x09...0x0D).contains(s[i]) { i += 1 } }
        func number() -> Double? {
            skip()
            let from = i
            if i < s.count, s[i] == UInt8(ascii: "-") || s[i] == UInt8(ascii: "+") { i += 1 }
            var dot = false
            while i < s.count {
                if (0x30...0x39).contains(s[i]) { i += 1 } else if s[i] == UInt8(ascii: "."), !dot { dot = true; i += 1 }
                else if s[i] == UInt8(ascii: "e") || s[i] == UInt8(ascii: "E"), i > from {
                    i += 1
                    if i < s.count, s[i] == UInt8(ascii: "-") || s[i] == UInt8(ascii: "+") { i += 1 }
                } else { break }
            }
            guard let v = Double(String(decoding: s[from..<i], as: UTF8.self)), v.isFinite else { i = from; return nil }
            return v
        }
        while true {
            skip()
            guard i < s.count else { return out }
            let c = Character(UnicodeScalar(s[i])), relative = c.isLowercase
            i += 1
            if c == "Z" || c == "z" { out.append(.close); at = start; continue }
            guard "MLHVCQ".contains(c.uppercased()), out.isEmpty == false || c.uppercased() == "M" else { return nil }
            var first = true
            while true {
                let mark = i
                guard let a = number() else { if first { return nil }; i = mark; break }
                func pair(_ x: Double) -> Point2D? { number().map { relative ? at + Point2D(x, $0) : Point2D(x, $0) } }
                func pair() -> Point2D? { number().flatMap(pair) }
                switch c.uppercased() {
                case "M":
                    guard let p = pair(a) else { return nil }
                    out.append(first ? .move(p) : .line(p)); at = p
                    if first { start = p }
                case "L": guard let p = pair(a) else { return nil }; out.append(.line(p)); at = p
                case "H": at = Point2D(relative ? at.x + a : a, at.y); out.append(.line(at))
                case "V": at = Point2D(at.x, relative ? at.y + a : a); out.append(.line(at))
                case "Q": guard let q = pair(a), let p = pair() else { return nil }; out.append(.quad(q, p)); at = p
                default: guard let q = pair(a), let r = pair(), let p = pair() else { return nil }; out.append(.curve(q, r, p)); at = p
                }
                first = false
            }
        }
    }

    public static func offset(_ elements: [Element], by d: Point2D) -> [Element] {
        elements.map { e in
            switch e {
            case .move(let a): .move(a + d)
            case .line(let a): .line(a + d)
            case .quad(let c, let a): .quad(c + d, a + d)
            case .curve(let c, let e, let a): .curve(c + d, e + d, a + d)
            case .close: .close
            }
        }
    }
}
