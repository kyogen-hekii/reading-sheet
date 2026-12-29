import Foundation
import RSFormat

/// アプリのサンドボックスの中の置き場所。
public struct StoreHome: Equatable, Sendable {
    /// `Application Support/`
    public let root: URL
    public init(applicationSupport root: URL) { self.root = root }

    /// 書き込みのジャーナル。**Vault に移す前の正本を含む**ので、端末のバックアップの対象にする。
    public var journal: URL { root.appending(path: "RSJournal") }
    /// 派生キャッシュ。いつ消えても作り直せる。バックアップからは除く。
    public var cache: URL { root.appending(path: "RSCache") }
    public var launchState: URL { root.appending(path: "launch_state.json") }

    func prepare() throws {
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        #if os(iOS)
        // 要Mac確認: ロック中の拾いと章末の記録も書けるようにする（§4.20）。フォルダに付けると、中に作るファイルが引き継ぐ。
        try FileManager.default.setAttributes(
            [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: journal.path)
        // 要Mac確認: キャッシュはバックアップから除く。
        var url = cache
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        #endif
    }
}

/// `RSJournal/<vault_id>/` の中の置き方。
///
/// ```
/// sheets/<sheet_id>/   Vault のパッケージの中と同じ名前・同じ中身
/// transfer/<sheet_id>.json   控え（ファイルごとの、Vault に移し終えた長さとハッシュ）
/// system/logs/…  system/pending/…  system/conflicts/…   `_system/` の分
/// ```
/// 設計の `transfer.sqlite` は、依存を Foundation だけにするため、シートごとの JSON にした（NOTES）。
struct JournalPaths: Equatable, Sendable {
    let root: URL
    init(home: StoreHome, vaultID: UUID) { root = home.journal.appending(path: vaultID.rsString) }

    var sheets: URL { root.appending(path: "sheets") }
    func sheet(_ id: UUID) -> URL { sheets.appending(path: id.rsString) }
    func ledger(_ id: UUID) -> URL { root.appending(path: "transfer/\(id.rsString).json") }
    var system: URL { root.appending(path: "system") }
    var systemLedger: URL { root.appending(path: "transfer/system.json") }
    var status: URL { root.appending(path: "transfer/status.json") }

    func sheetIDs() -> [UUID] { Files.names(in: sheets).compactMap(UUID.init(rsString:)) }
}

/// 移し替えの控え。無くしても、次の移し替えが中身を比べて正しく続ける。
struct Ledger: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        /// Vault に移し終えた長さと、その部分のハッシュ
        var length: Int
        var sha256: String
        /// そのときのジャーナルのファイルの長さ。書きかけの末尾があれば `length` より大きい。
        var journalSize: Int
        /// 最後に移した時刻（UNIX ミリ秒）
        var movedAt: Int64
        /// ジャーナルからは消した
        var purged = false
    }
    /// パッケージの中の相対パス → 控え
    var entries: [String: Entry] = [:]

    static func load(_ url: URL) -> Ledger { Files.decode(Ledger.self, from: url) ?? Ledger() }
    func save(_ url: URL) throws { try Files.write(Files.encode(self), to: url) }
}

/// ジャーナルの中のファイル 1 つ。
struct JournalFile: Equatable, Sendable {
    /// 並びは移す順（§4.20 の手順 2）。指される側が先。
    enum Kind: Int, Comparable, Sendable {
        case manifest, asset, edition, ink, ops, exchange, snapshot, view
        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }

        init?(path: String) {
            switch path.split(separator: "/").first {
            case "sheet.json" where !path.contains("/"): self = .manifest
            case "assets": self = .asset
            case "editions": self = .edition
            case "ink": self = .ink
            case "ops": self = .ops
            case "llm": self = .exchange
            case "snapshots": self = .snapshot
            case "view": self = .view
            default: return nil
            }
        }
        /// 後ろに足すだけのファイル
        var isAppendOnly: Bool { self == .ink || self == .ops || self == .exchange }
        /// 書いた後は変わらないファイル
        var isImmutable: Bool { self == .asset || self == .edition }
    }
    var path: String
    var kind: Kind
    var size: Int

    static func list(_ package: URL) -> [JournalFile] {
        Files.tree(package).compactMap { path in
            guard let kind = Kind(path: path), let size = Files.size(package.appending(path: path)) else { return nil }
            return JournalFile(path: path, kind: kind, size: size)
        }.sorted { a, b in
            if a.kind != b.kind { return a.kind < b.kind }
            // edition.json がそろった印になるよう、版の中では最後に置く。
            let (x, y) = (a.path.hasSuffix("/edition.json"), b.path.hasSuffix("/edition.json"))
            if a.kind == .edition, x != y { return y }
            return a.path.utf8.lexicographicallyPrecedes(b.path.utf8)
        }
    }

    /// 書きかけの末尾を除いた長さ。もう書き足さないファイルに使う。
    static func boundary(_ kind: Kind, _ data: Data) -> Int {
        switch kind {
        case .ops: return Ops.read(data).validLength
        case .ink: return Ink.read(data).validLength
        case .exchange: return data.lastIndex(of: 0x0A).map { $0 + 1 - data.startIndex } ?? 0
        default: return data.count
        }
    }
}

/// `ops/<device>/<session>.jsonl` などのパス。
enum SegmentPath {
    static func ops(_ device: String, _ session: String) -> String { "ops/\(device)/\(session).jsonl" }
    static func ink(_ device: String, _ session: String) -> String { "ink/\(device)/\(session).inkc" }
    static func exchange(_ device: String, _ session: String) -> String { "llm/\(device)/\(session).jsonl" }
}
