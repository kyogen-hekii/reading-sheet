import Foundation
import RKTypeset
import enum RSFormat.JSONValue

/// Vault の中の置き場所（§4.2）。
public enum BiblePath {
    public static let root = "_system/bible"
    public static let patterns = root + "/patterns"
    public static let applications = root + "/applications"
    public static let cases = root + "/cases"
    public static let proposals = root + "/proposals"
    public static let index = root + "/INDEX.md"
    public static let changelog = root + "/CHANGELOG.md"
    public static let marks = "_system/skills/akapen/marks.json"
    public static func skill(_ name: SkillName) -> String { "_system/skills/\(name.rawValue)/SKILL.md" }
    static func pattern(_ id: String, _ file: String) -> String { "\(patterns)/\(id)/\(file)" }
    static func revision(_ id: String, _ rev: Int) -> String { pattern(id, "revisions/\(rev).json") }
}

/// 型コレクションの操作で起きる問題。
public enum BibleError: Error, Equatable, Sendable {
    case unknownPattern(String)
    case unknownProposal(String)
    /// もう承認か却下が済んでいる
    case decided(String)
    /// 見ていた版の後で、同じ項目がほかで変えられていた。どちらにするかをユーザーに聞く（§15.3.4）
    case conflict(id: String, fields: [String])
    /// 提案の後で型の骨格が変わり、差分を当てられない
    case stale(String)
    case invalid([Issue])
    /// 確度の低い解釈に、まだ答えていない
    case unanswered([String])
}

/// 型の側の値（Codable）を、LLM に渡す JSON にする。
func json(_ v: some Encodable) throws -> JSONValue { try JSONValue(parsing: PatternJSON.encode(v, pretty: false)) }
extension JSONValue {
    var text: String { get throws { String(decoding: try serialized(), as: UTF8.self) } }
    func decode<T: Decodable>(_ t: T.Type) throws -> T { try PatternJSON.decode(t, serialized()) }
}
