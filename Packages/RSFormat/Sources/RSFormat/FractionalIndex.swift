import Foundation

/// 分数インデックス（`region.add` の `order`、`obj.add` の `z`、`page.move`）。
///
/// 2 つの間にいつでも新しい値を作れる文字列で、バイト列としての大小が並び順になる。
/// 形は `a0`・`a1`・`a0V`: 先頭の 1 文字が整数部の桁数（`a`＝1 桁、`b`＝2 桁、…、`Z`＝負の 1 桁、`Y`＝負の 2 桁、…）、
/// 続いて整数部、残りが小数部。数字は 0-9A-Za-z の 62 進。
public enum FractionalIndex {
    private static let digits = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz".utf8)

    /// `lower` と `upper` の間の値。nil は端（先頭より前、末尾より後）を表す。
    /// 形が正しくないか、`lower < upper` でなければ nil。
    public static func between(_ lower: String?, _ upper: String?) -> String? {
        let a = lower.map { Array($0.utf8) }, b = upper.map { Array($0.utf8) }
        guard a.map(isValid) ?? true, b.map(isValid) ?? true else { return nil }
        if let a, let b, !a.lexicographicallyPrecedes(b) { return nil }

        let result: [UInt8]?
        switch (a, b) {
        case (nil, nil):
            result = Array("a0".utf8)
        case (nil, let b?):
            let (integer, fraction) = split(b)
            if !fraction.isEmpty {
                result = integer
            } else if let previous = decrement(integer) {
                result = previous
            } else {
                result = nil
            }
        case (let a?, nil):
            let (integer, fraction) = split(a)
            result = increment(integer) ?? integer + midpoint(fraction, nil)
        case (let a?, let b?):
            let (ai, af) = split(a), (bi, bf) = split(b)
            if ai == bi {
                result = ai + midpoint(af, bf)
            } else if let next = increment(ai), next.lexicographicallyPrecedes(b) {
                result = next
            } else {
                result = ai + midpoint(af, nil)
            }
        }
        return result.map { String(decoding: $0, as: UTF8.self) }
    }

    /// `lower` と `upper` の間に、順番に並ぶ値を `count` 個作る（章のリージョンをまとめて作るとき）。
    public static func sequence(_ count: Int, after lower: String? = nil, before upper: String? = nil) -> [String]? {
        var out: [String] = []
        var previous = lower
        for _ in 0..<count {
            guard let next = between(previous, upper) else { return nil }
            out.append(next)
            previous = next
        }
        return out
    }

    public static func isValid(_ text: String) -> Bool { isValid(Array(text.utf8)) }

    private static func isValid(_ s: [UInt8]) -> Bool {
        guard let head = s.first, let length = integerLength(head), s.count >= length, s.allSatisfy({ value($0) != nil }) else {
            return false
        }
        // 小数部の末尾の 0 は、同じ値の別の書き方になるので認めない。
        return s.count == length || s.last != digits[0]
    }

    private static func value(_ c: UInt8) -> Int? { digits.firstIndex(of: c) }

    /// 先頭の文字を含む整数部の長さ。
    private static func integerLength(_ head: UInt8) -> Int? {
        switch head {
        case UInt8(ascii: "a")...UInt8(ascii: "z"): return Int(head - UInt8(ascii: "a")) + 2
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): return Int(UInt8(ascii: "Z") - head) + 2
        default: return nil
        }
    }

    private static func split(_ s: [UInt8]) -> ([UInt8], [UInt8]) {
        let length = integerLength(s[0])!
        return (Array(s[..<length]), Array(s[length...]))
    }

    private static func increment(_ integer: [UInt8]) -> [UInt8]? {
        var out = integer
        for i in stride(from: out.count - 1, to: 0, by: -1) {
            let v = value(out[i])! + 1
            if v < 62 {
                out[i] = digits[v]
                return out
            }
            out[i] = digits[0]
        }
        // 桁上がり
        switch integer[0] {
        case UInt8(ascii: "Z"): return Array("a0".utf8)
        case UInt8(ascii: "z"): return nil
        default:
            let head = integer[0] + 1
            return [head] + [UInt8](repeating: digits[0], count: integerLength(head)! - 1)
        }
    }

    private static func decrement(_ integer: [UInt8]) -> [UInt8]? {
        var out = integer
        for i in stride(from: out.count - 1, to: 0, by: -1) {
            let v = value(out[i])! - 1
            if v >= 0 {
                out[i] = digits[v]
                return out
            }
            out[i] = digits[61]
        }
        switch integer[0] {
        case UInt8(ascii: "a"): return Array("Zz".utf8)
        case UInt8(ascii: "A"): return nil
        default:
            let head = integer[0] - 1
            return [head] + [UInt8](repeating: digits[61], count: integerLength(head)! - 1)
        }
    }

    /// 小数部 `a` と `b` の間（`b` が nil なら 1 の手前まで）。結果の末尾は 0 にならない。
    private static func midpoint(_ a: [UInt8], _ b: [UInt8]?) -> [UInt8] {
        if let b {
            // 共通の先頭はそのまま残す（a の足りない桁は 0 とみなす）。
            var n = 0
            while n < b.count, (n < a.count ? a[n] : digits[0]) == b[n] { n += 1 }
            if n > 0 { return Array(b[..<n]) + midpoint(Array(a.dropFirst(n)), Array(b[n...])) }
        }
        let low = a.first.map { value($0)! } ?? 0
        let high = b?.first.map { value($0)! } ?? 62
        if high - low > 1 { return [digits[(low + high) / 2]] }
        // 隣り合う数字
        if let b, b.count > 1 { return [b[0]] }
        return [digits[low]] + midpoint(Array(a.dropFirst()), nil)
    }
}
