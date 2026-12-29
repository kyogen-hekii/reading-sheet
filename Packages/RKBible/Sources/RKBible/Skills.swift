import Foundation
import RKTypeset
import enum RSFormat.Digest
import enum RSFormat.JSONValue

public enum SkillName: String, Codable, CaseIterable, Sendable { case kumihan, akapen }

/// スキル文書（`_system/skills/<name>/SKILL.md`。§7.11）。
public struct SkillDocument: Equatable, Sendable {
    public var name: SkillName
    public var text: String
    /// 版の `job.bible_rev` に残すハッシュ
    public var sha256: String { Digest.sha256Hex(Data(text.utf8)) }
    public init(name: SkillName, text: String) { self.name = name; self.text = text }

    static let learnedHeading = "学んだ規則"

    /// 「学んだ規則」の節の末尾に 1 行足す。節が無ければ、文書の末尾に作る。
    func adding(rule: String, day: String, cases: [String]) -> SkillDocument {
        let line = Self.line(rule: rule, day: day, cases: cases)
        // Windows のエディタで直すと、改行が CRLF になっていることがある
        let newline = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        while lines.last?.isEmpty == true { lines.removeLast() }
        guard !lines.contains(line) else { return self }
        if let section = Self.learnedSection(lines) {
            var end = section.upperBound
            while end > section.lowerBound + 1, lines[end - 1].allSatisfy(\.isWhitespace) { end -= 1 }
            // 見出しや説明の文のすぐ下には、1 行空けてから箇条を始める
            lines.insert(contentsOf: lines[end - 1].hasPrefix("- ") ? [line] : ["", line], at: end)
        } else { lines += ["", "## \(Self.learnedHeading)", "", line] }
        return SkillDocument(name: name, text: lines.joined(separator: newline) + newline)
    }

    /// 「学んだ規則」の見出しの行から、同じ深さか、より浅い次の見出しの前まで。コードの囲みの中の `#` は見出しではない。
    private static func learnedSection(_ lines: [String]) -> Range<Int>? {
        var head: (line: Int, level: Int)?, isFenced = false
        for (i, l) in lines.enumerated() {
            if l.drop(while: \.isWhitespace).hasPrefix("```") { isFenced.toggle() }
            let level = l.prefix { $0 == "#" }.count
            guard !isFenced, (1...6).contains(level), l.dropFirst(level).first?.isWhitespace == true else { continue }
            if let head { if level <= head.level { return head.line..<i } } else if l.contains(learnedHeading) { head = (i, level) }
        }
        return head.map { $0.line..<lines.count }
    }

    private static func line(rule: String, day: String, cases: [String]) -> String {
        let one = rule.split(whereSeparator: \.isNewline).joined(separator: " ")
        return "- \(day) \(one)" + (cases.isEmpty ? "" : "（\(cases.joined(separator: "、"))）")
    }
}

/// 直しの種類。同じ種類の直しが重なったかを数えるために、種類を決めておく。
public enum AkapenFix: String, Codable, CaseIterable, Sendable {
    /// 語句を強調する（囲み・太字・下線）
    case emphasis
    /// 書き込みを注記か語りとして足す
    case note
    /// 図を大きくする
    case enlarge
    /// そのまま残す
    case keep
    case move
    case delete
    /// 説明を足す（問いとして答えを織り込む）
    case explain
    /// 書かれた文のとおりに直す
    case instruct
    case other
}

/// 赤ペンの印の辞書（`marks.json`。§7.8）。
public struct MarkDictionary: Codable, Equatable, Sendable {
    public struct Mark: Codable, Equatable, Sendable {
        public var id: String, name: String
        /// 印の形の出所（実物の箇所）。実物に無いものは null
        public var origin: String?
        /// 考えられる直しの種類。先に書いたものを優先する
        public var fixes: [AkapenFix]
        /// 直しの意味。ユーザーが変えられる
        public var meaning: String
    }
    public var format: String, marks: [Mark]
    public static let formatID = "rs-marks/1"

    public init(data: Data) throws {
        self = try PatternJSON.decode(Self.self, data)
        guard format == Self.formatID else { throw Issue("format", "形式が \(Self.formatID) ではなく \(format)") }
        guard Set(marks.map(\.id)).count == marks.count, marks.allSatisfy({ !$0.id.isEmpty && !$0.fixes.isEmpty }) else { throw Issue("marks", "印の id が重なっているか、直しの種類が無い") }
    }
    public func encoded() throws -> Data { try PatternJSON.encode(self) }
    public func mark(_ id: String) -> Mark? { marks.first { $0.id == id } }
}

/// 読み込んだスキル文書一式。ファイルが無いか読めなければ、アプリに入っている初版を使う。
public struct SkillSet: Equatable, Sendable {
    public var kumihan = SkillDocument(name: .kumihan, text: String(decoding: PackageResources.kumihan_md, as: UTF8.self))
    public var akapen = SkillDocument(name: .akapen, text: String(decoding: PackageResources.akapen_md, as: UTF8.self))
    public var marks = try! MarkDictionary(data: Data(PackageResources.marks_json))
    public init() {}

    public subscript(_ name: SkillName) -> SkillDocument {
        get { name == .kumihan ? kumihan : akapen }
        set { if name == .kumihan { kumihan = newValue } else { akapen = newValue } }
    }

    /// 赤ペンのジョブの system に入れる文。スキルの本文と印の辞書を続けて書く。
    var akapenText: String {
        get throws { akapen.text + "\n## 印の辞書（marks.json）\n\n" + (try json(marks.marks).text) + "\n" }
    }
}
