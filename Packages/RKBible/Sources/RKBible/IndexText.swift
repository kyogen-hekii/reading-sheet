import RKTypeset

extension Bible {
    /// 人が読む型の一覧（`INDEX.md`）。
    var indexText: String {
        func cell(_ s: String) -> String { s.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
        func origin(_ p: Pattern) -> String {
            switch p.origin {
            case .handout(let h): "\(h.doc) p.\(h.page)（\(h.candidateId)）"
            case .sheet(let s): "『\(s.bookTitle)』\(s.lap) 周目 \(s.rid)"
            }
        }
        let groups: [(String, [Pattern.Status])] = [
            ("使っている型", [.active]), ("一時停止", [.paused]), ("登録前の候補", [.candidate]), ("引退・取り消し・却下", [.retired, .withdrawn, .rejected]),
        ]
        var out = "# 型の一覧\n\nアプリが作り直すファイルです。直すときは `patterns/<ID>/pattern.json` を編集します。\n"
        for (title, statuses) in groups {
            let list = collection.entries.map(\.pattern).filter { statuses.contains($0.status) }
            guard !list.isEmpty else { continue }
            out += "\n## \(title)\n\n| ID | 名前 | 段 | 版 | 出所 | 周回 | 本の種類 | 渡した・使った・採用 | 説明 |\n|---|---|---|---|---|---|---|---|---|\n"
            for p in list {
                let when = p.when, s = p.stats
                out += "| \(p.id) | \(cell(p.name)) | \(p.level.rawValue) | \(p.rev) | \(cell(origin(p))) | \(when.lapKinds.isEmpty ? "すべて" : when.lapKinds.joined(separator: "、")) | "
                    + "\(when.bookTypes.isEmpty ? "すべて" : cell(when.bookTypes.joined(separator: "、"))) | \(s.offered)・\(s.used)・\(s.adopted) | \(cell(p.description)) |\n"
            }
        }
        return out
    }

    /// 変更の履歴（`CHANGELOG.md`）。型の changelog と、型のほかへ反映した提案から作る。
    var changelogText: String {
        var entries: [(at: String, line: String)] = []
        for p in collection.entries.map(\.pattern) {
            for c in p.changelog {
                let from = [c.proposal].compactMap { $0 } + (c.cases ?? [])
                entries.append((c.at, "\(p.id)「\(p.name)」rev \(c.rev): \(c.reason)（\(([c.by] + from).joined(separator: "、"))）"))
            }
        }
        for p in proposals where p.status == .approved && p.target != .pattern {
            let what = p.target == .marks ? "印の辞書「\(p.targetId)」" : "スキル \(p.targetId)"
            entries.append((p.decidedAt ?? p.at, "\(what): \(p.reason)（\(([p.source.rawValue, p.id] + p.evidence).joined(separator: "、"))）"))
        }
        let sorted = entries.sorted { ($1.at, $0.line) < ($0.at, $1.line) }
        return "# 型とスキルの変更履歴\n\nアプリが作り直すファイルです。新しい順。\n\n"
            + sorted.map { "- \($0.at) \($0.line.replacingOccurrences(of: "\n", with: " "))\n" }.joined()
    }
}
