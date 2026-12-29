import Foundation
import RSFormat

public enum FlowError: Error, Equatable, Sendable {
    case unknownRun(String)
    case unknownPattern(String)
    /// 検証を通らなかった
    case invalid([Issue])
    /// 読んだ後に、ほかの書き手が変えていた。読み直してからやり直す
    case conflict(String)
    /// 今の状態ではできない
    case unavailable(String)
}

/// `_system/flows/` のファイル操作。
///
/// アプリでは RSStore（ファイル協調つきの `readSystemFile`・`writeSystemFile`）につなぐ。パスは `_system/flows/` からの相対。
public protocol FlowFiles: Sendable {
    /// 無ければ nil
    func read(_ path: String) throws -> Data?
    /// 今の中身の sha256 が `expectedHash`（無いはずなら nil）と違えば `FlowError.conflict`。
    func write(_ path: String, _ data: Data, expectedHash: String?) throws
    func append(_ path: String, _ data: Data) throws
    /// フォルダの中の名前（無ければ空）
    func list(_ path: String) throws -> [String]
}

/// ふつうのフォルダに読み書きする。
public struct DiskFlowFiles: FlowFiles {
    public let root: URL
    public init(root: URL) { self.root = root }

    public func read(_ path: String) throws -> Data? {
        let url = root.appending(path: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }
    public func write(_ path: String, _ data: Data, expectedHash: String?) throws {
        guard try read(path).map(Digest.sha256Hex) == expectedHash else { throw FlowError.conflict(path) }
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
    public func append(_ path: String, _ data: Data) throws {
        let file = try DiskAppendFile(url: root.appending(path: path))
        try file.append(data)
        try file.synchronize()
    }
    public func list(_ path: String) throws -> [String] {
        let url = root.appending(path: path)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: url.path).sorted()
    }
}

/// パターンと、本に属さない割り当ての置き場所（§15.4.1）。
public actor FlowStore {
    private let files: any FlowFiles
    private var author: OpAuthor
    private let now: @Sendable () -> Date
    private var library = FlowLibrary()

    public init(files: any FlowFiles, author: OpAuthor, now: @escaping @Sendable () -> Date = { Date() }) {
        self.files = files
        self.author = author
        self.now = now
    }

    private static func current(_ id: String) -> String { "patterns/\(id)/flow.json" }
    private static func revision(_ id: String, _ rev: Int) -> String { "patterns/\(id)/revisions/\(rev).json" }

    // MARK: 起動時

    /// 語彙を書き出し、まだ無い初期在庫を登録する。すでにあるものは（ユーザーが直していても）触らない。
    public func prepare() throws {
        try overwrite("vocab.json", try FlowVocab.json.prettyPrinted())
        var added = false
        for (data, pattern) in zip(FlowSeeds.files, FlowSeeds.patterns) where try files.read(Self.current(pattern.id)) == nil {
            if try files.read(Self.revision(pattern.id, pattern.rev)) == nil {
                try files.write(Self.revision(pattern.id, pattern.rev), data, expectedHash: nil)
            }
            try files.write(Self.current(pattern.id), data, expectedHash: nil)
            added = true
        }
        try reload()
        if added { try writeIndex() }
    }

    /// すべてのパターンを読み直す。不正な `flow.json` は採用せず、直前の有効な版（`revisions/`）で続ける。
    @discardableResult
    public func reload() throws -> FlowLibrary {
        var next = FlowLibrary()
        for id in try files.list("patterns") {
            for name in try files.list("patterns/\(id)/revisions") where name.hasSuffix(".json") {
                guard let data = try files.read("patterns/\(id)/revisions/\(name)"), let pattern = try? Self.decode(data).get(),
                    pattern.id == id, "\(pattern.rev).json" == name
                else { continue }
                next.add(pattern)
            }
            guard let data = try files.read(Self.current(id)) else { continue }
            switch Self.decode(data) {
            case .success(let pattern) where pattern.id == id:
                // 書き換わらない写しのある版は、写しの方が正しい（手で直したものは `adoptManualEdits` で新しい版になる）。
                if next.pattern(pattern.reference) == nil { next.add(pattern) }
            case .success(let pattern):
                next.issues[id] = [Issue(path: "id", message: "フォルダの名前と違う: \(pattern.id)")]
            case .failure(let error):
                if case .invalid(let issues) = error { next.issues[id] = issues }
            }
        }
        library = next
        return next
    }

    private static func decode(_ data: Data) -> Result<FlowPattern, FlowError> {
        let issues = FlowValidate.check(data).filter { $0.severity == .error }
        guard issues.isEmpty else { return .failure(.invalid(issues)) }
        do { return .success(try FlowPattern(json: JSONValue(parsing: data))) } catch {
            return .failure(.invalid([Issue(path: "", message: "\(error)")]))
        }
    }

    // MARK: パターン

    public func patterns(_ slot: FlowSlot? = nil) -> [FlowPattern] { library.patterns(slot) }
    public func load(_ reference: FlowReference) -> FlowPattern? { library.pattern(reference) }
    public func currentLibrary() -> FlowLibrary { library }

    /// `flow.json` の今の中身の sha256。`save` に渡す。
    public func hash(of id: String) throws -> String? { try files.read(Self.current(id)).map(Digest.sha256Hex) }

    /// 新しい版として保存する。`rev` は、今ある最新の版の次に振り直す。
    ///
    /// - Parameters:
    ///   - reason: 改訂の理由（`changelog`）
    ///   - from: 改訂のもと。画面での編集なら `"manual"`
    @discardableResult
    public func save(_ pattern: FlowPattern, expectedHash: String?, reason: String, from: JSONValue = "manual") throws -> FlowPattern {
        let path = Self.current(pattern.id)
        guard try hash(of: pattern.id) == expectedHash else { throw FlowError.conflict(path) }
        let revisions = try files.list("patterns/\(pattern.id)/revisions").compactMap { Int($0.dropLast(".json".count)) }
        var next = pattern
        next.rev = max(revisions.max() ?? 0, library.latest(pattern.id)?.rev ?? 0) + 1
        next.changelog = next.changelog.filter { ($0["rev"]?.intValue ?? 0) < next.rev } + [[
            "rev": JSONValue(next.rev), "at": .string(Timestamp.local(now())), "by": .string(author.device), "reason": .string(reason),
            "from": from,
        ]]
        let issues = FlowValidate.check(next.json).filter { $0.severity == .error }
        guard issues.isEmpty else { throw FlowError.invalid(issues) }
        let data = try next.json.prettyPrinted()
        // 写しを先に書く。途中で落ちても、flow.json が写しの無い版を指すことは無い。
        try files.write(Self.revision(next.id, next.rev), data, expectedHash: nil)
        try files.write(path, data, expectedHash: expectedHash)
        library.add(next)
        library.issues[next.id] = nil
        try writeIndex()
        return next
    }

    /// Windows などで `flow.json` を直接直したものを、新しい版として取り込む。不正なものは取り込まない。
    /// 版の番号まで上げてあれば、その番号のまま写しを残す。
    @discardableResult
    public func adoptManualEdits() throws -> [FlowPattern] {
        try reload()
        var out: [FlowPattern] = []
        for id in try files.list("patterns") {
            guard let data = try files.read(Self.current(id)), case .success(let edited) = Self.decode(data), edited.id == id else { continue }
            if try files.read(Self.revision(id, edited.rev)) == nil {
                try files.write(Self.revision(id, edited.rev), data, expectedHash: nil)
                out.append(edited)
                continue
            }
            // 写しと同じなら、直していない（同期の途中で、最新の写しより古い flow.json が届いていることもある）。
            if library.pattern(edited.reference)?.json == edited.json { continue }
            out.append(try save(edited, expectedHash: Digest.sha256Hex(data), reason: "ファイルを直接編集"))
        }
        if !out.isEmpty { try writeIndex() }
        return out
    }

    // MARK: 割り当て（期間・いつも）

    public func bindings() throws -> [FlowRun.Stamped<FlowBinding>] {
        var state = FlowState()
        for name in try files.list("bindings") where name.hasSuffix(".jsonl") {
            for op in Ops.read(try files.read("bindings/" + name) ?? Data()).ops { state.merge(op) }
        }
        return state.bindings
    }

    public func bind(_ binding: FlowBinding) throws {
        guard !binding.belongsToSheet else { throw FlowError.unavailable("周回と本の割り当ては、シートの op に書く") }
        try write(.bind(binding))
    }
    public func unbind(_ id: String) throws { try write(.unbind(id)) }

    private func write(_ op: FlowOp) throws {
        try files.append("bindings/\(author.device).jsonl", Ops.encode([author.op(op.body, grp: author.beginGroup())]))
    }

    // MARK: 人が読む一覧（生成物）

    private func overwrite(_ path: String, _ data: Data) throws {
        let old = try files.read(path)
        guard old != data else { return }
        try files.write(path, data, expectedHash: old.map(Digest.sha256Hex))
    }

    private func writeIndex() throws {
        try overwrite("INDEX.md", Data(Self.index(library).utf8))
        try overwrite("CHANGELOG.md", Data(Self.changelog(library).utf8))
    }

    private static func cell(_ text: String) -> String {
        text.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ")
    }

    static func index(_ library: FlowLibrary) -> String {
        let titles: [FlowSlot: String] = [
            .lap: "周回の運び方", .typeset: "生成・清書の発動", .landing: "結論の落下", .promotion: "型の昇格", .extra: "そのほか",
        ]
        var out = "# 運び方の一覧\n\nアプリが作り直すファイルです。直すときは `patterns/<ID>/flow.json` を編集します。\n"
        for slot in FlowSlot.allCases {
            let patterns = library.patterns(slot)
            guard !patterns.isEmpty else { continue }
            out += "\n## \(titles[slot]!)\n\n| ID | 名前 | 版 | 状態 | 出所 | 説明 |\n|---|---|---|---|---|---|\n"
            for p in patterns {
                let name = p.key.map { "\($0) \(p.name)" } ?? p.name
                out += "| \(p.id) | \(cell(name)) | \(p.rev) | \(p.status.rawValue) | \(p.origin["kind"]?.stringValue ?? "") | \(cell(p.description)) |\n"
            }
        }
        return out
    }

    static func changelog(_ library: FlowLibrary) -> String {
        var entries: [(at: String, line: String)] = []
        for p in library.patterns() {
            for entry in p.changelog {
                let at = entry["at"]?.stringValue ?? ""
                entries.append((at, "- \(at) \(p.id)「\(p.name)」rev \(entry["rev"]?.intValue ?? 0): \(entry["reason"]?.stringValue ?? "")（\(entry["by"]?.stringValue ?? "")）\n"))
            }
        }
        let sorted = entries.sorted { ($1.at, $0.line) < ($0.at, $1.line) }
        return "# 運び方の変更履歴\n\nアプリが作り直すファイルです。新しい順。\n\n" + sorted.map(\.line).joined()
    }
}
