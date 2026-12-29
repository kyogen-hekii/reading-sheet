import Foundation
import RKTypeset
import enum RSFormat.Timestamp

/// 人が読む一覧（生成物）。`notectl`（`Tools/notectl/src/notectl/bible.py`）も同じファイルを作り直すので、書式をそろえてある。
extension Bible {
    /// 型の一覧（`INDEX.md`）。
    var indexText: String {
        let groups: [(Pattern.Status, String)] = [
            (.active, "使う型"), (.paused, "休ませている型"), (.candidate, "登録前の候補"), (.retired, "引退した型"), (.rejected, "登録しなかった候補"), (.withdrawn, "指名を取り消した型"),
        ]
        var out = "# 型の一覧\n\n作り直されるファイルです。直すときは `patterns/<ID>/pattern.json` を編集します。\n"
        for (status, title) in groups {
            let list = collection.entries.map(\.pattern).filter { $0.status == status }
            guard !list.isEmpty else { continue }
            out += "\n## \(title)\n\n| ID | 名前 | 単位 | 版 | 出所 | 使った回数 | 説明 |\n|---|---|---|---|---|---|---|\n"
            for p in list {
                let origin = switch p.origin {
                case .handout(let h): "\(h.doc) p.\(h.page)"
                case .sheet(let s): "『\(s.bookTitle)』\(s.rid)"
                }
                out += "| \(p.id) | \(Self.cell(p.name)) | \(p.level.rawValue) | \(p.rev) | \(Self.cell(origin)) | \(p.stats.used) | \(Self.cell(p.description)) |\n"
            }
        }
        let broken = issues.filter { $0.severity == .error && $0.code.hasPrefix("pattern.") }
        if !broken.isEmpty { out += "\n## 読めない型\n\n" + broken.map { "- \(Self.cell($0.message))\n" }.joined() }
        return out
    }

    /// 変更の履歴（`CHANGELOG.md`）。新しい順。
    ///
    /// 型の行は、型の `changelog` から作り直す。スキルを直した理由は、承認した提案のほかに `notectl` が書いた行にもあり、
    /// ほかに記録が無いので、前の一覧の行を残す（いま読めない型の行も残す）。
    func changelogText(old: String) -> String {
        let readable = Set(collection.entries.map(\.pattern.id))
        var lines: [(at: String, line: String)] = []
        for p in collection.entries.map(\.pattern) {
            for c in p.changelog {
                let cases = (c.cases ?? []).isEmpty ? "" : "、" + c.cases!.joined(separator: "・")
                lines.append((c.at, "- \(c.at) 〔型 \(p.id)「\(Self.cell(p.name))」〕rev \(c.rev): \(Self.cell(c.reason))（\(c.by)\(cases)）"))
            }
        }
        var kept: Set<String> = []
        for line in old.split(whereSeparator: \.isNewline).map(String.init) {
            guard let m = line.wholeMatch(of: /- (\S+) 〔(型|スキル) ([A-Za-z0-9_-]+).*/), !(m.2 == "型" && readable.contains(String(m.3))) else { continue }
            lines.append((String(m.1), line))
            kept.insert(line)
        }
        for p in proposals where p.status == .approved && p.target != .pattern {
            // 印の辞書は、スキル akapen のフォルダにある
            let (skill, what) = p.target == .marks ? (SkillName.akapen.rawValue, "印の辞書「\(p.targetId)」: ") : (p.targetId, "")
            let at = p.decidedAt ?? p.at, cases = p.evidence.isEmpty ? "" : "、" + p.evidence.joined(separator: "・")
            let line = "- \(at) 〔スキル \(skill)〕\(p.id): \(Self.cell(what + p.reason))（\(p.source.rawValue)\(cases)）"
            if kept.insert(line).inserted { lines.append((at, line)) }
        }
        // 時差の違う書き方が混ざっても、時刻の順に並べる
        let sorted = lines.enumerated().map { (ms: Timestamp.parse($1.at) ?? 0, n: $0, line: $1.line) }.sorted { ($1.ms, $0.n) < ($0.ms, $1.n) }
        return "# 型とスキルの変更履歴\n\n作り直されるファイルです。新しい順。\n\n" + sorted.map { $0.line + "\n" }.joined()
    }

    private static func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
}
