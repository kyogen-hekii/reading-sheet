import Foundation

/// ルビ `｜漢字《かんじ》` を含む本文（§8.3）。読み方の規則は、レーン B の SMD（`RKTypeset.SMDText`）と同じである。
public struct RubyText: Equatable, Sendable {
    /// ルビを外した文（親文字だけ）
    public private(set) var display = ""
    /// ルビの読み（出てきた順）
    public private(set) var readings: [String] = []

    public init(_ source: String) {
        let s = Array(source.unicodeScalars)
        var out = String.UnicodeScalarView()
        func text(_ range: Range<Int>) -> String.UnicodeScalarView { String.UnicodeScalarView(s[range]) }
        func find(_ mark: Unicode.Scalar, from start: Int) -> Int? { start < s.count ? s[start...].firstIndex(of: mark) : nil }
        var i = 0
        while i < s.count {
            if s[i] == "｜", let open = find("《", from: i + 1), open > i + 1, let close = find("》", from: open + 1), close > open + 1,
                !s[(i + 1)..<close].contains(where: { $0 == "｜" || $0 == "\n" })
            {
                out.append(contentsOf: s[(i + 1)..<open])
                readings.append(String(text((open + 1)..<close)))
                i = close + 1
            } else {
                out.append(s[i])
                i += 1
            }
        }
        display = String(out)
    }
}
