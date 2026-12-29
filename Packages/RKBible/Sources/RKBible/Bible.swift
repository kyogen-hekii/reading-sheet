import Foundation
import RKTypeset
import RSLLM
import enum RSFormat.Digest
import enum RSFormat.JSONValue
import enum RSFormat.OpBody
import struct RSFormat.PatternNomination
import enum RSFormat.RSID
import enum RSFormat.Timestamp

/// 型への変更 1 項目。
public enum PatternEdit: Equatable, Sendable {
    case name(String), description(String), elements([String])
    case bookTypes([String]), lapKinds([String]), signals([String]), note(String?)
    case skeleton(Skeleton)
    /// 一時停止・再開・引退。引退なら後継を指せる
    case status(Pattern.Status, supersededBy: String? = nil)

    func apply(to e: inout PatternCollection.Entry) {
        switch self {
        case .name(let v): e.pattern.name = v
        case .description(let v): e.pattern.description = v
        case .elements(let v): e.pattern.elements = v
        case .bookTypes(let v): e.pattern.when.bookTypes = v
        case .lapKinds(let v): e.pattern.when.lapKinds = v
        case .signals(let v): e.pattern.when.signals = v
        case .note(let v): e.pattern.when.note = v
        case .skeleton(let v): e.skeleton = v
        case .status(let v, let next): e.pattern.status = v; e.pattern.supersededBy = next
        }
    }
    var field: String {
        switch self {
        case .name: "name"
        case .description: "description"
        case .elements: "elements"
        case .bookTypes: "when.book_types"
        case .lapKinds: "when.lap_kinds"
        case .signals: "when.signals"
        case .note: "when.note"
        case .skeleton: "skeleton"
        case .status: "status"
        }
    }
    /// この項目が 2 つの版で同じか。
    func isSame(_ a: PatternCollection.Entry, _ b: PatternCollection.Entry) -> Bool {
        let p = a.pattern, q = b.pattern
        return switch self {
        case .name: p.name == q.name
        case .description: p.description == q.description
        case .elements: p.elements == q.elements
        case .bookTypes: p.when.bookTypes == q.when.bookTypes
        case .lapKinds: p.when.lapKinds == q.when.lapKinds
        case .signals: p.when.signals == q.when.signals
        case .note: p.when.note == q.when.note
        case .skeleton: a.skeleton == b.skeleton
        case .status: p.status == q.status && p.supersededBy == q.supersededBy
        }
    }
}

/// 型コレクション・赤ペン・スキル文書の操作（`RKBible`。§3.4・§7）。
///
/// ファイルが正本で、ここに持つのは読み込んだ写し。ほかの端末や Windows で直されることがあるので、書く直前に読み直して重ねる。
public actor Bible {
    public nonisolated let files: any SystemFiles
    public nonisolated let device: String
    let now: @Sendable () -> Date
    let timeZone: TimeZone

    public private(set) var collection = PatternCollection()
    public internal(set) var usage = Usage()
    public internal(set) var cases: [AkapenCase] = []
    public internal(set) var proposals: [Proposal] = []
    public internal(set) var skills = SkillSet()
    /// 読めなかったもの。採用せずに知らせる
    public private(set) var issues: [Issue] = []

    public init(files: any SystemFiles, device: String, timeZone: TimeZone = .current, now: @escaping @Sendable () -> Date = { Date() }) {
        self.files = files; self.device = device; self.timeZone = timeZone; self.now = now
    }

    var timestamp: String { Timestamp.local(now(), timeZone: timeZone) }
    /// `<接頭辞>-<yyyymmdd>-<4桁>`
    public func newID(_ prefix: String) -> String { RSID.dated(prefix, at: now(), timeZone: timeZone) }

    // MARK: 読む

    public func load() async throws {
        var found: [Issue] = []
        let (c, problems) = try await PatternCollection.load(files)
        found += problems

        var u = Usage()
        for name in try await files.list(BiblePath.applications) where name.hasSuffix(".jsonl") {
            if let data = try await files.read("\(BiblePath.applications)/\(name)") { found += u.add(data) }
        }
        let (caseList, badCases) = try await readAll(AkapenCase.self, files.list(BiblePath.cases).filter { $0.hasPrefix("cs-") }.map { "\(BiblePath.cases)/\($0)/case.json" })
        let (proposalList, badProposals) = try await readAll(Proposal.self, files.list(BiblePath.proposals).filter { $0.hasPrefix("pp-") && $0.hasSuffix(".json") }.map { "\(BiblePath.proposals)/\($0)" })
        found += badCases + badProposals

        var s = SkillSet()
        for name in SkillName.allCases { if let d = try await files.read(BiblePath.skill(name)) { s[name].text = String(decoding: d, as: UTF8.self) } }
        if let d = try await files.read(BiblePath.marks) {
            do { s.marks = try MarkDictionary(data: d) } catch { found.append(Issue(.warning, "marks.read", "印の辞書を読めないので、初版を使う（\((error as? Issue)?.message ?? "\(error)")）")) }
        }
        (collection, usage, cases, proposals, skills, issues) = (c, u, caseList, proposalList, s, found)
    }

    private func readAll<T: Decodable & Sendable>(_ type: T.Type, _ paths: [String]) async throws -> ([T], [Issue]) {
        var out: [T] = [], bad: [Issue] = []
        for p in paths {
            guard let data = try await files.read(p) else { continue }
            do { out.append(try PatternJSON.decode(T.self, data)) } catch { bad.append(Issue(.warning, "bible.read", "\(p) を読めない（\(error)）")) }
        }
        return (out, bad)
    }

    /// 初めての Vault に、初期在庫とスキル文書の初版を置く。もうあるファイルには触らない。
    ///
    /// 初期在庫は候補（`candidate`）として置く。ユーザーが登録するまでは型ではなく、清書には渡らない（§7.3）。
    public func installDefaults() async throws {
        func put(_ path: String, _ data: Data) async throws {
            if try await files.read(path) == nil { try await files.write(path, data, expectedHash: nil) }
        }
        for e in try PatternCollection.initialInventory().0.entries.map(\.unregistered) {
            let id = e.pattern.id
            // pattern.json があれば、その型はもうこの Vault のもの
            guard try await files.read(BiblePath.pattern(id, "pattern.json")) == nil else { continue }
            try await put(BiblePath.revision(id, e.pattern.rev), Revision(e).encoded())
            try await put(BiblePath.pattern(id, e.pattern.skeleton), RSJSON.encode(e.skeleton, pretty: true))
            try await put(BiblePath.pattern(id, "pattern.json"), PatternJSON.encode(e.pattern))
        }
        let s = SkillSet()
        for name in SkillName.allCases { try await put(BiblePath.skill(name), Data(s[name].text.utf8)) }
        try await put(BiblePath.marks, s.marks.encoded())
        try await load()
        try await writeIndex()
    }

    /// 版の `job.bible_rev` に残す、型の版とスキルのハッシュの組（§7.11）。
    public var bibleRev: JSONValue {
        [
            "patterns": .object(.init(collection.activeRevs.sorted { $0.key < $1.key }.map { ($0.key, JSONValue($0.value)) })),
            "skills": [
                "kumihan": .string(skills.kumihan.sha256), "akapen": .string(skills.akapen.sha256),
                "marks": .string(((try? skills.marks.encoded()).map(Digest.sha256Hex)) ?? ""),
            ],
        ]
    }

    // MARK: 型を書く

    private func read(_ id: String) async throws -> PatternCollection.Entry {
        guard let p = try await files.read(BiblePath.pattern(id, "pattern.json")) else { throw BibleError.unknownPattern(id) }
        let pattern = try PatternJSON.decode(Pattern.self, p)
        guard let s = try await files.read(BiblePath.pattern(id, pattern.skeleton)) else { throw BibleError.invalid([Issue("pattern.read", "型 \(id): 骨格が無い")]) }
        return .init(pattern: pattern, skeleton: try RSJSON.decode(Skeleton.self, s))
    }

    private static func check(_ e: PatternCollection.Entry) throws {
        let problems = e.pattern.problems() + e.skeleton.problems()
        if problems.hasErrors { throw BibleError.invalid(problems) }
    }

    /// 版の番号を進めて、理由を残す。
    ///
    /// 書いている途中で落ちたときや、ほかの端末の書き込みとぶつかったときは、`pattern.json` の指していない写しが残る。
    /// 写しは不変なので、その番号は使わずに進み、履歴にはそのことを 1 行残す（履歴は版ごとに 1 つ要る）。
    private func advance(_ p: inout Pattern, reason: String, by: String, proposal: String? = nil, cases: [String]? = nil) async throws {
        let at = timestamp
        let last = try await files.list("\(BiblePath.patterns)/\(p.id)/revisions").compactMap { Int($0.dropLast(".json".count)) }.max() ?? 0
        while p.rev < last {
            p.rev += 1
            let lost = try await files.read(BiblePath.revision(p.id, p.rev)).flatMap { try? Revision($0).entry.pattern.changelog.last }
            p.changelog.append(.init(rev: p.rev, at: at, by: lost?.by ?? by, reason: "使われなかった版" + (lost.map { "（\($0.reason)）" } ?? "")))
        }
        p.rev += 1
        p.changelog.append(.init(rev: p.rev, at: at, by: by, reason: reason, proposal: proposal, cases: cases))
    }

    /// 新しい版を作る。変更の途中でほかの書き手とぶつかったら、読み直して重ね直す。
    private func save(
        _ id: String, reason: String, by: String, proposal: String? = nil, cases: [String]? = nil,
        _ change: (inout PatternCollection.Entry) throws -> Void
    ) async throws -> Pattern {
        var skeletonIsWritten = false
        for attempt in 1... {
            let patternPath = BiblePath.pattern(id, "pattern.json")
            let hash = try await files.read(patternPath).map(Digest.sha256Hex)
            let current = try await read(id)
            var next = current
            try change(&next)
            // 骨格だけを書いた所でぶつかったときは、読み直すと差が無く見える
            guard next != current || skeletonIsWritten else { return current.pattern }
            try await advance(&next.pattern, reason: reason, by: by, proposal: proposal, cases: cases)
            try Self.check(next)
            do {
                // 写しを先に書く。途中で落ちても、pattern.json が写しの無い版を指すことは無い
                try await files.write(BiblePath.revision(id, next.pattern.rev), Revision(next).encoded(), expectedHash: nil)
                if next.skeleton != current.skeleton {
                    let old = try RSJSON.encode(current.skeleton), path = BiblePath.pattern(id, current.pattern.skeleton), new = try RSJSON.encode(next.skeleton, pretty: true)
                    try await files.update(path) { data in
                        guard let data, try RSJSON.encode(RSJSON.decode(Skeleton.self, data)) == old else { throw SystemFileError.conflict(path) }
                        return new
                    }
                    skeletonIsWritten = true
                }
                try await files.write(patternPath, PatternJSON.encode(next.pattern), expectedHash: hash)
            } catch SystemFileError.conflict(let p) {
                if attempt >= 3 { throw SystemFileError.conflict(p) }
                continue
            }
            collection = collection.setting(next, revision: true)
            try await writeIndex()
            return next.pattern
        }
        throw BibleError.unknownPattern(id)  // ここには来ない
    }

    /// 版を上げずに pattern.json だけを直す（統計と、指名の取り消し）。
    private func touch(_ id: String, _ change: @escaping @Sendable (inout Pattern) -> Void) async throws {
        try await files.update(BiblePath.pattern(id, "pattern.json")) { data in
            guard let data else { throw BibleError.unknownPattern(id) }
            var p = try PatternJSON.decode(Pattern.self, data)
            let old = p
            change(&p)
            return p == old ? nil : try PatternJSON.encode(p)
        }
        guard var e = collection.entry(id) else { return }
        change(&e.pattern)
        collection = collection.setting(e, revision: false)
    }

    /// 型を直して、新しい版にする（`RKBible.revise`）。
    /// - Parameter base: 画面で見ていた版。その後で同じ項目がほかで変えられていたら `BibleError.conflict` を投げる
    @discardableResult
    public func revise(_ id: String, _ edits: [PatternEdit], reason: String, base: Int? = nil) async throws -> Pattern {
        try await revise(id, edits, reason: reason, by: "user", base: base)
    }

    func revise(_ id: String, _ edits: [PatternEdit], reason: String, by: String, base: Int? = nil, proposal: String? = nil, cases: [String]? = nil) async throws -> Pattern {
        let seen = base.flatMap { collection.entry(PatternRef(id: id, rev: $0)) }
        return try await save(id, reason: reason, by: by, proposal: proposal, cases: cases) { e in
            if let seen {
                let fields = edits.filter { edit in
                    var wanted = e
                    edit.apply(to: &wanted)
                    return !edit.isSame(seen, e) && !edit.isSame(wanted, e)
                }.map(\.field)
                if !fields.isEmpty { throw BibleError.conflict(id: id, fields: fields) }
            }
            for edit in edits { edit.apply(to: &e) }
        }
    }

    /// 型を引退させる（`RKBible.retire`）。消さないので、使った版からは今までどおり引ける。
    @discardableResult
    public func retire(_ id: String, reason: String, supersededBy: String? = nil) async throws -> Pattern {
        if let supersededBy, collection.entry(supersededBy) == nil { throw BibleError.unknownPattern(supersededBy) }
        return try await revise(id, [.status(.retired, supersededBy: supersededBy)], reason: reason, by: "user")
    }

    /// Windows などでファイルを直接直した型を、新しい版として取り込む。形の正しくないものは取り込まない（`load` の `issues` に出る）。
    @discardableResult
    public func adoptManualEdits() async throws -> [String] {
        try await load()
        var out: [String] = []
        for e in collection.entries where e.pattern.status != .candidate && e.pattern.status != .rejected {
            guard var copy = collection.entry(PatternRef(id: e.pattern.id, rev: e.pattern.rev)) else { continue }
            // 版を上げずに書き換えてよい項目は、直したうちに入れない
            copy.pattern.stats = e.pattern.stats
            if e.pattern.status == .withdrawn { copy.pattern.status = .withdrawn }
            guard copy != e else { continue }
            // もう直してあるので、中身は変えずに版だけを上げる
            try await adopt(edited: e)
            out.append(e.pattern.id)
        }
        return out
    }

    private func adopt(edited e: PatternCollection.Entry) async throws {
        let id = e.pattern.id, path = BiblePath.pattern(id, "pattern.json"), hash = try await files.read(path).map(Digest.sha256Hex)
        var next = e
        try await advance(&next.pattern, reason: "ファイルを直接編集", by: "user")
        try await files.write(BiblePath.revision(id, next.pattern.rev), Revision(next).encoded(), expectedHash: nil)
        try await files.write(path, PatternJSON.encode(next.pattern), expectedHash: hash)
        collection = collection.setting(next, revision: true)
        try await writeIndex()
    }

    // MARK: 指名（§7.5）

    public struct Nominated: Sendable {
        public var pattern: Pattern
        /// シートに書く `pat.nominate`
        public var op: OpBody
        /// 名前や説明の案が、まだ付いていない（事象 `pattern.nominated` の `tidy_pending`）
        public var tidyPending: Bool { pattern.tidy == .pending }
    }

    /// 選んだ部分を型にする（`RKBible.nominate`）。
    /// - Parameters:
    ///   - suggestion: 先に頼んであった案（`suggest`）。オフラインなら nil で、`pattern.tidy` が後で整える
    ///   - example: 選んだ部分の切り抜き（手書き込みの PNG）
    public func nominate(_ selection: Selection, _ meta: NominationMeta, suggestion: TidySuggestion? = nil, example: Data? = nil) async throws -> Nominated {
        try await register(RKBible.nominate(selection, meta).entry, suggestion, example, nameIsGiven: meta.name != nil)
    }

    /// 版の無い 1 周目の部分を型にする。
    public func nominate(_ draft: DraftSelection, _ meta: NominationMeta, suggestion: TidySuggestion? = nil, example: Data? = nil) async throws -> Nominated {
        try await register(RKBible.nominate(draft, meta), suggestion, example, nameIsGiven: meta.name != nil)
    }

    private func register(_ entry: PatternCollection.Entry, _ suggestion: TidySuggestion?, _ example: Data?, nameIsGiven: Bool) async throws -> Nominated {
        var e = entry
        let id = e.pattern.id
        if example == nil { e.pattern.example = nil }
        if let suggestion {
            suggestion.apply(to: &e, keepsName: nameIsGiven)
            e.pattern.tidy = .done
        }
        try Self.check(e)
        if let name = e.pattern.example, let example { try await files.write(BiblePath.pattern(id, name), example, expectedHash: nil) }
        try await files.write(BiblePath.revision(id, 1), Revision(e).encoded(), expectedHash: nil)
        try await files.write(BiblePath.pattern(id, e.pattern.skeleton), RSJSON.encode(e.skeleton, pretty: true), expectedHash: nil)
        try await files.write(BiblePath.pattern(id, "pattern.json"), PatternJSON.encode(e.pattern), expectedHash: nil)
        collection = collection.setting(e, revision: true)
        try await writeIndex()
        guard case .sheet(let s) = e.pattern.origin else { throw BibleError.invalid([Issue("origin.kind", "シートからの指名ではない")]) }
        return Nominated(pattern: e.pattern, op: .patNominate(PatternNomination(
            patternID: id, rev: 1, rid: s.rid, eid: s.eid, bids: s.bids, sids: s.sids.compactMap(UUID.init(rsString:)), oids: s.oids.compactMap(UUID.init(rsString:)),
            bbox: [s.bbox.x, s.bbox.y, s.bbox.w, s.bbox.h])))
    }

    /// シートの `pat.nominate` が取り消された（やり直された）。型のファイルは消さない（§7.4）。
    public func setNomination(_ id: String, isLive: Bool) async throws {
        try await touch(id) { p in
            guard case .sheet = p.origin else { return }
            if isLive, p.status == .withdrawn { p.status = .active }
            if !isLive, p.status == .active || p.status == .paused { p.status = .withdrawn }
        }
        try await writeIndex()
    }

    /// 整えが済んでいない型。
    public var untidy: [String] { collection.entries.filter { $0.pattern.tidy == .pending && $0.pattern.status == .active }.map(\.pattern.id) }

    /// 名前・説明・手がかりを整える（操作 `pattern.tidy`）。ユーザーが付けた名前と手がかりは変えない。
    /// - Parameter material: 選んだ部分の画像と中身。もう手に入らなければ、骨格だけで頼む
    @discardableResult
    public func tidy(_ id: String, material: TidyMaterial = TidyMaterial(), client: LLMClient, options: LLMCallOptions) async throws -> Pattern {
        let entry = try await read(id)
        guard entry.pattern.tidy != .done else { return entry.pattern }
        let s = try await suggest(entry, material, client: client, options: options)
        return try await save(id, reason: s.goodPoint.isEmpty ? "名前と説明を整えた" : "名前と説明を整えた: \(s.goodPoint)", by: "nominate") { e in
            guard e.pattern.tidy != .done else { return }
            s.apply(to: &e, keepsName: !e.hasDefaultName)
            e.pattern.tidy = .done
        }
    }

    // MARK: 適用の記録（§7.6 の 5）

    private func append(_ lines: [any Encodable]) async throws {
        var data = Data()
        for l in lines { data += try PatternJSON.encode(l, pretty: false) + [0x0A] }
        try await files.append("\(BiblePath.applications)/\(device).jsonl", data)
        usage.add(data)
    }

    private func refreshStats(_ ids: Set<String>) async throws {
        for id in ids.sorted() where collection.entry(id) != nil {
            let s = usage.stats(id)
            try await touch(id) { $0.stats = s }
        }
    }

    /// 清書の結果を記録して、使った型の統計を書き直す。
    public func record(_ r: TypesetResult) async throws {
        let at = timestamp
        let offer = Offer(at: at, sheetId: r.sheetID, rid: r.rid, eid: r.eid, lap: r.lap, lapKind: r.lapKind, mode: r.mode, patterns: r.offered)
        try await append([offer] + r.uses.map {
            Application(at: at, pattern: $0.pattern, sheetID: r.sheetID, rid: r.rid, eid: r.eid, sid: $0.sid, mode: r.mode, outcome: $0.isAdopted ? .adopted : .discarded)
        })
        try await refreshStats(Set(r.offered.map(\.id) + r.uses.map(\.pattern.id)))
    }

    func recordAkapen(_ c: AkapenCase, _ marks: [(sid: String, pattern: PatternRef, count: Int)]) async throws {
        guard !marks.isEmpty else { return }
        try await append(marks.map {
            Application(at: c.at, pattern: $0.pattern, sheetID: c.sheetId, rid: c.rid, eid: c.beforeEid, sid: $0.sid, mode: .auto, outcome: .edited, akapenCase: c.id, marks: $0.count)
        })
        try await refreshStats(Set(marks.map(\.pattern.id)))
    }

    /// 清書に渡す型の一覧（`RKBible.catalog`）。
    public func catalog(_ context: CatalogContext) throws -> PatternCatalog { try collection.catalog(context) }

    /// 一覧に添える見本の画像（上位 4 件）。
    public func examples(_ catalog: PatternCatalog) async throws -> [(id: String, image: LLMImage)] {
        var out: [(id: String, image: LLMImage)] = []
        for p in catalog.withExamples {
            if let d = try await files.read(BiblePath.pattern(p.id, p.example!)) { out.append((p.id, LLMImage(data: d, mime: "image/png", isReusable: true))) }
        }
        return out
    }

    /// 型タブの「効き目」（§7.8）。
    /// - Parameter lap: 周回を絞るとき
    public func metrics(lap: Int? = nil) -> BibleMetrics {
        var m = BibleMetrics()
        let offers = usage.offers.filter { lap == nil || $0.lap == lap }
        m.typesets = Set(offers.map(\.eid)).count
        m.marks = cases.filter { lap == nil || $0.lap == lap }.reduce(0) { $0 + $1.marks.count }
        for e in collection.entries {
            let s = usage.stats(e.pattern.id)
            if s.offered > 0 { m.adoption[e.pattern.id] = Double(s.adopted) / Double(s.offered) }
        }
        for (region, list) in Dictionary(grouping: offers, by: { "\($0.sheetId)/\($0.rid)" }) { m.retypesets[region] = Set(list.map(\.eid)).count - 1 }
        return m
    }

    // MARK: 人が読む一覧（生成物）

    func writeIndex() async throws {
        let index = Data(indexText.utf8)
        try await files.update(BiblePath.index) { _ in index }
        for attempt in 1... {
            let old = try await files.read(BiblePath.changelog), new = Data(changelogText(old: String(decoding: old ?? Data(), as: UTF8.self)).utf8)
            guard new != old else { return }
            do { return try await files.write(BiblePath.changelog, new, expectedHash: old.map(Digest.sha256Hex)) } catch SystemFileError.conflict where attempt < 3 { continue }
        }
    }
}
