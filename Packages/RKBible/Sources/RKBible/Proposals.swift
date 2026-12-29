import Foundation
import RKTypeset
import RSLLM
import enum RSFormat.Digest
import enum RSFormat.JSONValue

extension Bible {
    /// まだ決めていない提案（型タブの一覧に出す）。新しい順。
    public var openProposals: [Proposal] { proposals.filter { $0.status == .open }.sorted { ($0.at, $0.id) > ($1.at, $1.id) } }

    func write(_ p: Proposal, expected: Proposal.Status?) async throws {
        let data = try PatternJSON.encode(p)
        try await files.update("\(BiblePath.proposals)/\(p.id).json") { old in
            let status = try old.map { try PatternJSON.decode(Proposal.self, $0).status }
            // ほかの端末で先に決めていたら、上書きしない
            guard status == expected else { throw BibleError.decided(p.id) }
            return data
        }
        proposals.removeAll { $0.id == p.id }
        proposals.append(p)
    }

    /// 提案の変更を、型への変更にする。今と同じなら nil。
    static func edit(_ c: Proposal.Change, on e: PatternCollection.Entry) throws -> PatternEdit? {
        let texts = c.texts.filter { !$0.isEmpty }
        func one() throws -> String {
            guard texts.count == 1 else { throw BibleError.invalid([Issue("proposal", "\(c.field.rawValue) の値は 1 つ書く")]) }
            return texts[0]
        }
        let edit: PatternEdit
        switch c.field {
        case .name: edit = .name(try one())
        case .description: edit = .description(try one())
        case .signals: edit = .signals(texts)
        case .lapKinds:
            // 空は「制限なし」の意味なので、条件を全部外す提案にはしない
            guard !texts.isEmpty, texts.allSatisfy(Pattern.lapKinds.contains) else { throw BibleError.invalid([Issue("proposal", "周回の種類が違う")]) }
            edit = .lapKinds(texts)
        case .status:
            guard let s = Pattern.Status(rawValue: try one()) else { throw BibleError.invalid([Issue("proposal", "知らない状態")]) }
            edit = .status(s)
        case .skeleton:
            var w = e.skeleton.wire
            w.blocks = try WireDoc(sections: [WireSection(sid: "s1")], blocks: w.blocks).patched(c.patch).blocks
            edit = .skeleton(try Skeleton(w))
        case .rule, .text, .meaning: throw BibleError.invalid([Issue("proposal", "型の \(c.field.rawValue) は無い")])
        }
        var next = e
        edit.apply(to: &next)
        return next == e ? nil : edit
    }

    /// 骨格を変える提案の、前と後（承認する前に見比べるため）。骨格の提案でなければ nil。
    public func skeletons(_ p: Proposal) throws -> (before: Skeleton, after: Skeleton)? {
        guard p.target == .pattern, p.change.field == .skeleton, let e = collection.entry(p.targetId) else { return nil }
        guard case .skeleton(let after)? = try Self.edit(p.change, on: e) else { return (e.skeleton, e.skeleton) }
        return (e.skeleton, after)
    }

    /// 提案を承認して反映する。型なら版が上がり、次の清書から使われる（§7.8）。
    @discardableResult
    public func approve(_ id: String) async throws -> Proposal {
        guard var p = proposals.first(where: { $0.id == id }) else { throw BibleError.unknownProposal(id) }
        guard p.status == .open else { throw BibleError.decided(id) }
        switch p.target {
        case .pattern:
            guard let e = collection.entry(p.targetId) else { throw BibleError.unknownPattern(p.targetId) }
            // 前に反映まで済んで、印だけ付け損ねていたら、もう一度は当てない
            if !e.pattern.changelog.contains(where: { $0.proposal == id }) {
                if p.change.field == .skeleton, let base = p.baseRev, base != e.pattern.rev, collection.entry(PatternRef(id: p.targetId, rev: base))?.skeleton != e.skeleton {
                    throw BibleError.stale(id)
                }
                if let edit = try Self.edit(p.change, on: e) {
                    _ = try await revise(p.targetId, [edit], reason: p.reason, by: p.source == .akapen ? "akapen" : "user", base: p.baseRev, proposal: id, cases: p.evidence.isEmpty ? nil : p.evidence)
                }
            }
        case .skill:
            guard let name = SkillName(rawValue: p.targetId), let rule = p.change.texts.first, p.change.field == .rule else { throw BibleError.invalid([Issue("proposal", "スキルへの提案の形が違う")]) }
            let builtin = skills[name], day = String(p.at.prefix(10)), evidence = p.evidence
            @Sendable func added(_ data: Data?) -> SkillDocument {
                SkillDocument(name: name, text: data.map { String(decoding: $0, as: UTF8.self) } ?? builtin.text).adding(rule: rule, day: day, cases: evidence)
            }
            try await files.update(BiblePath.skill(name)) { Data(added($0).text.utf8) }
            skills[name] = added(try await files.read(BiblePath.skill(name)))
        case .marks:
            guard let meaning = p.change.texts.first, p.change.field == .meaning else { throw BibleError.invalid([Issue("proposal", "印の辞書への提案の形が違う")]) }
            let mark = p.targetId, current = skills.marks
            @Sendable func changed(_ data: Data?) throws -> MarkDictionary {
                var d = try data.map(MarkDictionary.init(data:)) ?? current
                guard let i = d.marks.firstIndex(where: { $0.id == mark }) else { throw BibleError.invalid([Issue("marks", "印 \(mark) が辞書に無い")]) }
                d.marks[i].meaning = meaning
                return d
            }
            try await files.update(BiblePath.marks) { try changed($0).encoded() }
            skills.marks = try changed(try await files.read(BiblePath.marks))
        }
        p.status = .approved
        p.decidedAt = timestamp
        try await write(p, expected: .open)
        try await writeIndex()
        return p
    }

    @discardableResult
    public func reject(_ id: String) async throws -> Proposal {
        guard var p = proposals.first(where: { $0.id == id }) else { throw BibleError.unknownProposal(id) }
        guard p.status == .open else { throw BibleError.decided(id) }
        p.status = .rejected
        p.decidedAt = timestamp
        try await write(p, expected: .open)
        return p
    }

    /// アプリの中でスキルの本文を直す。理由を CHANGELOG に残すために、承認済みの提案として記録する（§7.11）。
    /// - Parameter base: 直し始めたときの本文
    public func editSkill(_ name: SkillName, text: String, base: String, reason: String) async throws {
        let path = BiblePath.skill(name), current = try await files.read(path)
        guard current.map({ String(decoding: $0, as: UTF8.self) }) ?? skills[name].text == base else { throw SystemFileError.conflict(path) }
        guard text != base else { return }
        try await files.write(path, Data(text.utf8), expectedHash: current.map(Digest.sha256Hex))
        skills[name].text = text
        let at = timestamp
        try await write(
            Proposal(format: Proposal.formatID, id: newID("pp"), at: at, source: .user, target: .skill, targetId: name.rawValue, change: .init(.text), reason: reason, evidence: [], status: .approved, decidedAt: at),
            expected: nil)
        try await writeIndex()
    }

    // MARK: 適用条件の見直し（§7.9。操作 `pattern.review`）

    /// 採用率を周回の種類ごとに集計し、条件の見直しを提案する。
    ///
    /// - 条件に入っている周回で、5 回以上渡して採用が 3 割未満 → その周回を外す。それしか無ければ一時停止にする。
    /// - 条件に無い周回で、型を当てて使い、2 回以上かつ 7 割以上採用された → その周回を足す。
    /// - Returns: 新しく作った提案。1 件ごとに事象 `proposal.created`（`source: adoption`）を出す
    @discardableResult
    public func review() async throws -> [Proposal] {
        var out: [Proposal] = []
        for e in collection.entries where e.pattern.status == .active {
            let p = e.pattern
            // 条件を変えた後に渡した分だけで数える。前の条件での結果は、もう直した後の判断に使えない
            let since = p.changelog.map(\.rev).reversed().prefix { collection.entry(PatternRef(id: p.id, rev: $0))?.pattern.when.lapKinds == p.when.lapKinds }.last ?? p.rev
            let asked = proposals.filter { $0.target == .pattern && $0.targetId == p.id && $0.source == .adoption }
            for kind in ["pass", "deepen", "reharvest"] {
                let isIncluded = p.when.lapKinds.isEmpty || p.when.lapKinds.contains(kind)
                var list = usage.outcomes(p.id).filter { $0.lapKind == kind && $0.rev >= since }
                // 却下された提案と同じことは、その後の記録がまた溜まるまで言わない
                func isAsked(_ c: Proposal.Change) -> Bool {
                    let same = asked.filter { $0.change == c }
                    if same.contains(where: { $0.status == .open }) { return true }
                    if let last = same.filter({ $0.status == .rejected }).compactMap(\.decidedAt).max() { list.removeAll { $0.at <= last } }
                    return false
                }
                let change: Proposal.Change, reason: String
                if isIncluded {
                    let rest = (p.when.lapKinds.isEmpty ? ["pass", "deepen", "reharvest"] : p.when.lapKinds).filter { $0 != kind }
                    change = rest.isEmpty ? .init(.status, texts: ["paused"]) : .init(.lapKinds, texts: rest)
                    guard !isAsked(change) else { continue }
                    let adopted = list.count(where: \.isAdopted)
                    guard list.count >= Self.minOffered, Double(adopted) < Self.lowRate * Double(list.count) else { continue }
                    reason = "\(Self.lapNames[kind]!)の周回では \(list.count) 回渡して \(adopted) 回しか採用されていないので、" + (rest.isEmpty ? "一時停止にする" : "適用条件から外す")
                } else {
                    change = .init(.lapKinds, texts: p.when.lapKinds + [kind])
                    guard !isAsked(change) else { continue }
                    let used = list.filter(\.isUsed), adopted = used.count(where: \.isAdopted)
                    guard adopted >= Self.minExplicit, Double(adopted) >= Self.highRate * Double(used.count) else { continue }
                    reason = "\(Self.lapNames[kind]!)の周回で \(used.count) 回当てて \(adopted) 回採用されたので、適用条件に加える"
                }
                let new = Proposal(
                    format: Proposal.formatID, id: newID("pp"), at: timestamp, source: .adoption, target: .pattern, targetId: p.id, baseRev: p.rev, change: change, reason: reason, evidence: [], status: .open)
                try await write(new, expected: nil)
                out.append(new)
            }
        }
        return out
    }
    static let minOffered = 5, lowRate = 0.3, minExplicit = 2, highRate = 0.7
    private static let lapNames = ["pass": "通し", "deepen": "詰め", "reharvest": "再収穫"]
}
