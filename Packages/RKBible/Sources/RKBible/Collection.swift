import Foundation
import RKTypeset
import RSLLM

/// 型コレクション（`_system/bible/patterns/`。§7.0）。読むだけで、書き込みは `Bible` が受け持つ。
public struct PatternCollection: Sendable {
    public struct Entry: Equatable, Sendable {
        public var pattern: Pattern, skeleton: Skeleton
        public init(pattern: Pattern, skeleton: Skeleton) { self.pattern = pattern; self.skeleton = skeleton }
    }
    /// id の順。`pattern.json` の最新の版。
    public let entries: [Entry]
    /// 過去の版も含めた写し（`revisions/<rev>.json`）。
    let revisions: [PatternRef: Entry]

    public init() { self.init(entries: [], revisions: [:]) }
    init(entries: [Entry], revisions: [PatternRef: Entry]) { self.entries = entries; self.revisions = revisions }

    public func entry(_ id: String) -> Entry? { entries.first { $0.pattern.id == id } }

    /// 1 件を差し替えるか足したもの。
    func setting(_ e: Entry, revision: Bool) -> PatternCollection {
        let list = (entries.filter { $0.pattern.id != e.pattern.id } + [e]).sorted { $0.pattern.id < $1.pattern.id }
        var r = revisions
        if revision { r[PatternRef(id: e.pattern.id, rev: e.pattern.rev)] = e }
        return PatternCollection(entries: list, revisions: r)
    }

    /// 版（edition）が指している版の型。古い版は `revisions/` から返す（§7.4「当時の型で解釈できる」）。
    public func entry(_ ref: PatternRef) -> Entry? {
        if let r = revisions[ref] { return r }
        return entry(ref.id).flatMap { $0.pattern.rev == ref.rev ? $0 : nil }
    }

    /// 清書に渡してよい型の ID → 版。`unflatten` と `validate` にそのまま渡す。
    public var activeRevs: [String: Int] {
        Dictionary(uniqueKeysWithValues: entries.filter { $0.pattern.status == .active }.map { ($0.pattern.id, $0.pattern.rev) })
    }

    /// 1 つの型のフォルダの中身（`pattern.json`、`skeleton.json`、`revisions/<rev>.json`）。
    typealias Folder = (name: String, files: [String: Data])

    /// `patterns/` を読む。読めない型は採用せず、理由を返す（§4.19「不正なら採用せずに知らせる」）。ほかの型は使える。
    public static func load(_ dir: URL) throws -> (PatternCollection, [Issue]) {
        let fm = FileManager.default
        func json(_ at: URL) -> [String] { ((try? fm.contentsOfDirectory(atPath: at.path)) ?? []).filter { $0.hasSuffix(".json") } }
        var folders: [Folder] = []
        for name in try fm.contentsOfDirectory(atPath: dir.path) where !name.hasPrefix(".") {
            let at = dir.appendingPathComponent(name)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: at.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let paths = json(at) + json(at.appendingPathComponent("revisions")).map { "revisions/" + $0 }
            folders.append((name, try Dictionary(uniqueKeysWithValues: paths.map { ($0, try Data(contentsOf: at.appendingPathComponent($0))) })))
        }
        return assemble(folders)
    }

    /// 待たずに読める口から読む（画面の一覧）。パスは `patterns/` からの相対で、`list` は無いフォルダなら空を返す。
    public static func load(list: (String) throws -> [String], read: (String) throws -> Data?) throws -> (PatternCollection, [Issue]) {
        var folders: [Folder] = []
        for name in try list("") where !name.contains(".") {
            var found: [String: Data] = [:]
            for sub in ["", "revisions/"] {
                for f in try list(name + (sub.isEmpty ? "" : "/revisions")) where f.hasSuffix(".json") { found[sub + f] = try read("\(name)/\(sub)\(f)") }
            }
            folders.append((name, found))
        }
        return assemble(folders)
    }

    /// Vault の `_system/bible/patterns/` を読む。
    public static func load(_ files: any SystemFiles, at path: String = BiblePath.patterns) async throws -> (PatternCollection, [Issue]) {
        var folders: [Folder] = []
        for name in try await files.list(path) where !name.contains(".") {
            var found: [String: Data] = [:]
            for sub in ["", "revisions/"] {
                for f in try await files.list("\(path)/\(name)" + (sub.isEmpty ? "" : "/revisions")) where f.hasSuffix(".json") {
                    found[sub + f] = try await files.read("\(path)/\(name)/\(sub)\(f)")
                }
            }
            folders.append((name, found))
        }
        return assemble(folders)
    }

    static func assemble(_ folders: [Folder]) -> (PatternCollection, [Issue]) {
        var entries: [Entry] = [], revisions: [PatternRef: Entry] = [:], issues: [Issue] = []
        // 並びはファイルシステムによって違うので、名前の順にそろえる
        for (name, files) in folders.sorted(by: { $0.name < $1.name }) {
            func read(_ file: String) throws -> Data {
                guard let d = files[file] else { throw Issue("pattern.read", "\(file) が無い") }
                return d
            }
            do {
                let p = try PatternJSON.decode(Pattern.self, read("pattern.json"))
                var found = p.problems()
                if p.id != name { found.append(Issue("pattern.dir", "型 \(p.id): 置き場所の名前が \(name)")) }
                if p.skeleton.contains("/") || p.skeleton.hasPrefix(".") { found.append(Issue("pattern.skeleton", "型 \(p.id): 骨格は同じフォルダのファイル名で書く")) }
                guard !found.hasErrors else { issues += found; continue }
                let s = try RSJSON.decode(Skeleton.self, read(p.skeleton))
                found += s.problems()
                guard !found.hasErrors else { issues += found.map { var i = $0; i.message = "型 \(p.id): \(i.message)"; return i }; continue }
                entries.append(Entry(pattern: p, skeleton: s))

                // 登録した型は、どの版の写しも要る。欠けていても今の版は使えるので警告にとどめる。
                for rev in p.changelog.map(\.rev) where p.status != .candidate && p.status != .rejected {
                    do {
                        let r = try Revision(read("revisions/\(rev).json"))
                        guard r.entry.pattern.id == p.id, r.entry.pattern.rev == rev else { throw Issue("revision", "中身の id か rev が違う") }
                        if rev == p.rev, r.entry.skeleton != s { throw Issue("revision", "最新の版なのに、骨格が skeleton.json と違う") }
                        revisions[PatternRef(id: p.id, rev: rev)] = r.entry
                    } catch { issues.append(Issue(.warning, "revision", "型 \(p.id) の版 \(rev) の写しが使えない（\(describe(error))）")) }
                }
            } catch { issues.append(Issue("pattern.read", "型 \(name) を読めない（\(describe(error))）")) }
        }

        let ids = Set(entries.map(\.pattern.id))
        var candidates: [String: String] = [:]
        for p in entries.map(\.pattern) {
            for r in p.parents + [p.supersededBy].compactMap({ $0 }) where !ids.contains(r) {
                issues.append(Issue(.warning, "pattern.link", "型 \(p.id) が指す \(r) が無い"))
            }
            if case .handout(let h) = p.origin, p.status != .rejected {
                if let o = candidates[h.candidateId] { issues.append(Issue(.warning, "candidate.duplicate", "候補 \(h.candidateId) が \(o) と \(p.id) の 2 つある")) }
                candidates[h.candidateId] = p.id
            }
        }
        return (PatternCollection(entries: entries, revisions: revisions), issues)
    }

    private static func describe(_ e: Error) -> String { (e as? Issue)?.message ?? "\(e)" }

    /// 組み込みの初期在庫 C01〜C20（§7.3）。実物の矩形と PDF のハッシュがそろった、登録済み（`active`）の形をしている。
    /// Vault には、ユーザーが登録するまで候補として置く（`Bible.installDefaults`）。
    public static func initialInventory() throws -> (PatternCollection, [Issue]) {
        guard let u = Bundle.rkBibleInventory else { throw Issue("inventory", "初期在庫が組み込まれていない") }
        return try load(u.appendingPathComponent("patterns"))
    }
}

extension PatternCollection.Entry {
    /// 初期在庫の、ユーザーが登録する前の形（§7.3）。候補に戻し、登録の日時と端末を外す。
    public var unregistered: Self {
        guard case .handout(var h) = pattern.origin else { return self }
        var e = self
        h.registeredAt = nil; h.registeredBy = nil
        e.pattern.origin = .handout(h)
        e.pattern.status = .candidate
        return e
    }
}

extension Bundle {
    /// 組み込みの初期在庫の置き場所。
    static var rkBibleInventory: URL? { Bundle.module.url(forResource: "Inventory", withExtension: nil) }
}

/// `revisions/<rev>.json`: その版の pattern.json と骨格の完全な写し（不変）。`{"pattern":…,"skeleton":…}`。
public struct Revision: Equatable, Sendable {
    public var entry: PatternCollection.Entry
    public init(_ entry: PatternCollection.Entry) { self.entry = entry }

    // 型と骨格ではキーの読み方が違うので、分けて読み書きする
    public init(_ data: Data) throws {
        guard case .object(let o) = try JSONDecoder().decode(JSONValue.self, from: data), let p = o["pattern"], let s = o["skeleton"] else {
            throw Issue("revision", "pattern と skeleton が要る")
        }
        entry = .init(pattern: try PatternJSON.decode(Pattern.self, RSJSON.encode(p)), skeleton: try RSJSON.decode(Skeleton.self, RSJSON.encode(s)))
    }
    public func encoded() throws -> Data {
        let p = try JSONDecoder().decode(JSONValue.self, from: PatternJSON.encode(entry.pattern))
        let s = try JSONDecoder().decode(JSONValue.self, from: RSJSON.encode(entry.skeleton))
        return try RSJSON.encode(JSONValue.object(["pattern": p, "skeleton": s]), pretty: true)
    }
}
