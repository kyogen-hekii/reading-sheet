import Foundation
import RSFormat

/// Vault の中のファイルの読み書き。
///
/// アプリでは RSStore の `readSystemFile`・`writeSystemFile` につなぐ（§3.4）。パスは Vault の根からの相対。
public protocol SystemFiles: Sendable {
    /// 無ければ nil
    func read(_ path: String) async throws -> Data?
    /// 今の中身の sha256 が `expectedHash`（無いはずなら nil）と違えば `SystemFileError.conflict`
    func write(_ path: String, _ data: Data, expectedHash: String?) async throws
    func append(_ path: String, _ data: Data) async throws
    /// フォルダの中の名前（辞書順。無ければ空）
    func list(_ path: String) async throws -> [String]
}

public enum SystemFileError: Error, Equatable, Sendable {
    /// 読んだ後に、ほかの書き手が変えていた
    case conflict(String)
    case unsafePath(String)
}

extension SystemFiles {
    /// 読んで、変えて、書く。ぶつかったら読み直して、変更を重ね直す（§15.3.4）。
    /// - Parameter change: 今の中身から新しい中身を作る。nil を返せば書かない。何度か呼ばれることがある。
    public func update(_ path: String, attempts: Int = 3, _ change: @Sendable (Data?) throws -> Data?) async throws {
        for attempt in 1... {
            let current = try await read(path)
            guard let next = try change(current), next != current else { return }
            do {
                try await write(path, next, expectedHash: current.map(Digest.sha256Hex))
                return
            } catch SystemFileError.conflict(let p) {
                if attempt >= attempts { throw SystemFileError.conflict(p) }
            }
        }
    }
}

/// ふつうのフォルダに読み書きする（コマンドラインと試験用。ファイル協調はしない）。
public actor FolderFiles: SystemFiles {
    public nonisolated let root: URL
    public init(root: URL) { self.root = root }

    private func url(_ path: String) throws -> URL {
        guard !path.hasPrefix("/"), !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0.isEmpty }) else {
            throw SystemFileError.unsafePath(path)
        }
        return root.appending(path: path)
    }
    public func read(_ path: String) throws -> Data? {
        let u = try url(path)
        guard FileManager.default.fileExists(atPath: u.path) else { return nil }
        return try Data(contentsOf: u)
    }
    public func write(_ path: String, _ data: Data, expectedHash: String?) throws {
        guard try read(path).map(Digest.sha256Hex) == expectedHash else { throw SystemFileError.conflict(path) }
        let u = try url(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: u, options: .atomic)
    }
    public func append(_ path: String, _ data: Data) throws {
        let file = try DiskAppendFile(url: url(path))
        try file.append(data)
        try file.synchronize()
    }
    public func list(_ path: String) throws -> [String] {
        let u = try url(path)
        guard FileManager.default.fileExists(atPath: u.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(atPath: u.path).sorted()
    }
}

/// 交換ログを `SystemFiles` に追記する。
public struct ExchangeFile: ExchangeSink {
    let files: any SystemFiles
    let path: String
    /// - Parameter sheet: シートのパッケージ（Vault の根からの相対パス）
    public init(files: any SystemFiles, sheet: String, device: String, session: String) {
        self.files = files
        path = "\(sheet)/llm/\(device)/\(session).jsonl"
    }
    public func append(_ exchange: Exchange) async throws { try await files.append(path, exchange.line()) }
}

/// 役割ごとのシステムプロンプト。`_system/llm/prompts/<role>@<ver>.md`
public struct Prompt: Equatable, Sendable {
    public var role: String
    public var version: Int
    public var text: String
    /// 交換ログに書く名前（`ask@3`）
    public var name: String { "\(role)@\(version)" }
    public init(role: String, version: Int, text: String) { self.role = role; self.version = version; self.text = text }

    /// ファイル名から役割と版を読む。
    static func parse(_ file: String) -> (role: String, version: Int)? {
        guard file.hasSuffix(".md"), let at = file.lastIndex(of: "@"), let n = Int(file[file.index(after: at)...].dropLast(3)), n > 0, at > file.startIndex
        else { return nil }
        return (String(file[..<at]), n)
    }
}

/// `_system/llm/` の設定。ファイルが無ければ、アプリに入っている既定を使う。
public struct LLMSettings: Sendable {
    public static let folder = "_system/llm"

    public var router = Router.standard
    public var budget = BudgetLimits.standard
    public var prices = Prices.standard
    /// 役割 → いちばん新しい版
    public var prompts: [String: Prompt] = LLMSettings.builtinPrompts
    /// 読めなかったファイル。既定で続け、画面に知らせる
    public var problems: [String] = []

    public init() {}

    static let builtinPrompts: [String: Prompt] = {
        let list = [
            Prompt(role: "ask", version: 1, text: String(decoding: PackageResources.ask_1_md, as: UTF8.self)),
            Prompt(role: "conclude", version: 1, text: String(decoding: PackageResources.conclude_1_md, as: UTF8.self)),
            Prompt(role: "transcribe", version: 1, text: String(decoding: PackageResources.transcribe_1_md, as: UTF8.self)),
            Prompt(role: "mindmap", version: 1, text: String(decoding: PackageResources.mindmap_1_md, as: UTF8.self)),
            Prompt(role: "commentary", version: 1, text: String(decoding: PackageResources.commentary_1_md, as: UTF8.self)),
        ]
        return Dictionary(uniqueKeysWithValues: list.map { ($0.role, $0) })
    }()

    public static func load(_ files: any SystemFiles) async throws -> LLMSettings {
        var s = LLMSettings()
        func read<T>(_ name: String, _ make: (Data) throws -> T) async throws -> T? {
            guard let data = try await files.read("\(folder)/\(name)") else { return nil }
            do { return try make(data) } catch {
                s.problems.append("\(name): \(error)")
                return nil
            }
        }
        if let v = try await read("routing.json", Router.init(data:)) { s.router = v }
        if let v = try await read("budget.json", BudgetLimits.init(data:)) { s.budget = v }
        if let v = try await read("prices.json", Prices.init(data:)) { s.prices = v }
        for file in try await files.list("\(folder)/prompts") {
            guard let (role, version) = Prompt.parse(file), version >= s.prompts[role]?.version ?? 0,
                let data = try await files.read("\(folder)/prompts/\(file)")
            else { continue }
            s.prompts[role] = Prompt(role: role, version: version, text: String(decoding: data, as: UTF8.self))
        }
        return s
    }

    /// 本の図や見本画像の sha256 → file_id。キーのワークスペースが変わると使えなくなるので、`forget` で消せる。
    public static let filesPath = folder + "/files.json"
}

/// files.json（§4.14）。同じ画像を 2 度上げないための対応表。
public actor FileRefs {
    public struct Ref: Equatable, Sendable {
        public var id: String
        public var mime: String
        public var bytes: Int
    }
    private let files: (any SystemFiles)?
    private var refs: [String: Ref]?

    /// - Parameter files: nil なら覚えるだけで、ファイルには書かない
    public init(files: (any SystemFiles)?) { self.files = files }

    static func decode(_ data: Data?) -> [String: Ref] {
        guard let data, let entries = (try? JSONValue(parsing: data))?["files"]?.objectValue else { return [:] }
        var out: [String: Ref] = [:]
        for m in entries.members {
            if let id = m.value["file_id"]?.stringValue {
                out[m.key] = Ref(id: id, mime: m.value["mime"]?.stringValue ?? "", bytes: m.value["bytes"]?.intValue ?? 0)
            }
        }
        return out
    }
    static func encode(_ refs: [String: Ref]) throws -> Data {
        let entries = refs.sorted { $0.key < $1.key }.map { k, r -> (String, JSONValue) in
            (k, ["file_id": .string(r.id), "mime": .string(r.mime), "bytes": JSONValue(r.bytes)])
        }
        return try JSONValue.object(["format": "rs-files/1", "files": .object(JSONObject(entries))]).prettyPrinted()
    }

    private func load() async throws -> [String: Ref] {
        if let refs { return refs }
        let loaded = Self.decode(try await files?.read(LLMSettings.filesPath))
        if refs == nil { refs = loaded }
        return refs!
    }

    public func ref(_ sha256: String) async throws -> Ref? { try await load()[sha256] }

    public func remember(_ sha256: String, _ ref: Ref) async throws {
        _ = try await load()
        refs![sha256] = ref
        try await files?.update(LLMSettings.filesPath) { data in
            var all = Self.decode(data)
            all[sha256] = ref
            return try Self.encode(all)
        }
    }

    /// 送ったら「そのファイルは無い」と言われたものを消す。
    public func forget(_ ids: Set<String>) async throws {
        _ = try await load()
        refs = refs!.filter { !ids.contains($0.value.id) }
        try await files?.update(LLMSettings.filesPath) { data in try Self.encode(Self.decode(data).filter { !ids.contains($0.value.id) }) }
    }
}
