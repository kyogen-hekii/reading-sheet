import Foundation
import RSFormat

/// 正本の置き場所（§4.20）。
public enum VaultLocation: Equatable, Sendable {
    /// ふつうのフォルダ（試験と、iOS 以外）
    case folder(URL)
    /// ユーザーが選んだフォルダの、セキュリティスコープ付きブックマーク（既定）
    case bookmark(Data)
    /// アプリ専用の iCloud コンテナ（代替。Windows で見えるかは S3）
    case container(String?)
}

/// 置き場所を URL にする。ブックマークとコンテナは iOS の API が要るので、アプリ側で実装する。
///
/// 失敗は `StoreError` の `.needsPick`・`.stale`・`.unavailable` で返す（§3.4）。
public protocol VaultResolver: Sendable {
    func resolve(_ location: VaultLocation) throws -> URL
}

public struct FolderResolver: VaultResolver {
    public init() {}
    public func resolve(_ location: VaultLocation) throws -> URL {
        guard case .folder(let url) = location, Files.isDirectory(url) else { throw StoreError.unavailable }
        return url
    }
}

/// Vault への読み書きを包む協調ロック。iOS では NSFileCoordinator で実装する（§4.20）。
///
/// どちらも、終わるまで呼び出し元を待たせる。RSStore は裏の列からしか呼ばない（`SheetSession` の書き込みは通らない）。
/// - 本体には、協調が渡す URL（名前が変わっていることがある）を渡す。
/// - `timeout`（ms）で取れなければ取り消し、`StoreError.lockTimeout` を投げる。
/// - 読むときは、退避されたファイルの取り寄せもここで済ませる。
public protocol VaultCoordinator: Sendable {
    func write(at url: URL, timeout: Int64, _ body: (URL) throws -> Void) throws
    func read(at url: URL, timeout: Int64, _ body: (URL) throws -> Void) throws
}

/// 協調しない（同期デーモンのいない所と、試験で使う）。
public struct DirectCoordinator: VaultCoordinator {
    public init() {}
    public func write(at url: URL, timeout: Int64, _ body: (URL) throws -> Void) throws { try body(url) }
    public func read(at url: URL, timeout: Int64, _ body: (URL) throws -> Void) throws { try body(url) }
}

/// 開いた Vault。`vault.json` の `vault_id` で見分ける。
public struct Vault: Equatable, Sendable {
    public static let format = "rs-vault/1"

    public let root: URL
    public let id: UUID

    public var books: URL { root.appending(path: "books") }
    public var library: URL { root.appending(path: "library") }
    public var system: URL { root.appending(path: "_system") }

    /// 目印を読む。無ければ作る。
    ///
    /// シートか設定がもうあるのに目印が無いときは、同期の途中かもしれないので作らずに `.markerMissing` を投げる。
    /// `books/` だけがあるのは、アプリより先に本が配送されたときのふつうの姿なので、そのまま作る。
    /// - Parameter createMarker: ユーザーに確かめた後で、それでも作るとき true
    static func open(
        at root: URL, device: String, coordinator: any VaultCoordinator, timeout: Int64, now: Date, createMarker: Bool
    ) throws -> Vault {
        guard Files.isDirectory(root) else { throw StoreError.unavailable }
        let marker = root.appending(path: "vault.json")
        var found: Data?
        try coordinator.read(at: marker, timeout: timeout) { found = try? Data(contentsOf: $0) }
        if let found { return Vault(root: root, id: try parse(found)) }

        // 取り寄せ前（`.vault.json.icloud`）なら、目印はある。
        if Files.allNames(in: root).contains(".vault.json.icloud") { throw StoreError.unavailable }
        let hasContent = !Files.names(in: root.appending(path: "library")).isEmpty || !Files.names(in: root.appending(path: "_system")).isEmpty
        if hasContent, !createMarker { throw StoreError.markerMissing }
        let id = UUID()
        let json: JSONValue = [
            "format": .string(format), "vault_id": .string(id.rsString), "created_at": .string(Timestamp.local(now)), "created_by": .string(device),
        ]
        try coordinator.write(at: marker, timeout: timeout) { try Files.write(try json.prettyPrinted(), to: $0) }
        return Vault(root: root, id: id)
    }

    private static func parse(_ data: Data) throws -> UUID {
        guard let json = try? JSONValue(parsing: data), let format = json["format"]?.stringValue,
            let id = json["vault_id"]?.stringValue.flatMap(UUID.init(rsString:))
        else { throw StoreError.unsupportedVault("vault.json を読めない") }
        guard format == Self.format else { throw StoreError.unsupportedVault(format) }
        return id
    }
}

/// Vault の中のシートのパッケージを、名前ではなく `sheet.json` で見つける（§4.2）。
final class PackageIndex: @unchecked Sendable {
    struct Entry: Codable, Equatable, Sendable {
        /// `library/` からの相対パス
        var path: String
        var stamp: FileStamp
        var sheetID: UUID
        var bookID: String
        var title: String
    }
    private let cacheFile: URL
    private let lock = NSLock()
    private var known: [String: Entry]
    /// 同じ `sheet_id` のパッケージが 2 つ以上ある（フォルダごと写した、など）。使うのはパスが先のもの。
    private(set) var duplicates: [UUID: [String]] = [:]

    init(cacheFile: URL) {
        self.cacheFile = cacheFile
        let saved = Files.decode([Entry].self, from: cacheFile) ?? []
        known = Dictionary(saved.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// `library/**/*.sheet`。変わっていない `sheet.json` は読み直さない。
    func packages(in vault: Vault) -> [Entry] {
        lock.withLock {
            var out: [Entry] = []
            walk(vault.library, "") { path in
                let file = vault.library.appending(path: path).appending(path: "sheet.json")
                guard let stamp = Files.stamp(file) else { return }
                if let entry = known[path], entry.stamp == stamp { return out.append(entry) }
                guard let data = try? Data(contentsOf: file), let json = try? JSONValue(parsing: data), let m = try? SheetManifest(json: json)
                else { return }
                out.append(Entry(path: path, stamp: stamp, sheetID: m.sheetID, bookID: m.bookID, title: m.title))
            }
            let next = Dictionary(out.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            if next != known {
                known = next
                try? Files.write(Files.encode(out), to: cacheFile)
            }
            duplicates = Dictionary(grouping: out, by: \.sheetID).filter { $0.value.count > 1 }.mapValues { $0.map(\.path) }
            var seen: Set<UUID> = []
            return out.filter { seen.insert($0.sheetID).inserted }
        }
    }

    func find(_ sheetID: UUID, in vault: Vault) -> URL? {
        packages(in: vault).first { $0.sheetID == sheetID }.map { vault.library.appending(path: $0.path) }
    }

    private func walk(_ directory: URL, _ prefix: String, _ body: (String) -> Void) {
        for name in Files.names(in: directory) {
            if name.hasSuffix(".sheet") {
                body(prefix + name)
            } else if !name.hasSuffix(".pdfdoc"), Files.isDirectory(directory.appending(path: name)) {
                walk(directory.appending(path: name), prefix + name + "/", body)
            }
        }
    }
}
