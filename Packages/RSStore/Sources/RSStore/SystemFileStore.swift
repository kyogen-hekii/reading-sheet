import Foundation
import RSFormat

/// `_system/` の読み書き（型・スキル・設定・運び方。§3.4・§4.20）。パスはどれも `_system/` からの相対。
///
/// - **上書きするファイル**はまれにしか書かないので、ジャーナルを通さずに直接 Vault へ書く。書けないときだけ手元に置いて待ち、
///   書く直前に `expectedHash` を確かめ直す。読むときは、待っている新しい値をすぐに返す。
/// - **端末ごとの追記ログ**（割り当て・型の適用・計測）は、op と同じくジャーナルに書いてから移す。
public final class SystemFileStore: @unchecked Sendable {
    public enum WriteResult: Equatable, Sendable {
        case written
        /// Vault に書けないので、手元に置いて待っている。
        case queued
    }
    private struct Waiting: Codable, Equatable {
        /// Vault にあるはずの中身のハッシュ（無いはずなら nil）
        var expectedHash: String?
        var queuedAt: Int64
    }

    private let paths: JournalPaths
    /// 最後に読めた中身。Vault が使えない間も、設定や型を読めるようにする
    private let copies: URL
    private let coordinator: any VaultCoordinator
    private let tuning: StoreTuning
    private let now: @Sendable () -> Int64
    private let openFile: @Sendable (URL) throws -> any AppendFile
    private let journalChanged: @Sendable (Int) -> Void
    /// 自分が書いた、と走査に教える
    private let didWrite: @Sendable (_ path: String, _ hash: String) -> Void

    /// 上書きするファイルの順番を守る。協調ロックを待つ間も持っているので、追記の側では取らない。
    private let lock = NSLock()
    private var vault: Vault?
    private var waiting: [String: Waiting]
    /// 追記ログの方。Vault を待つことは無い。両方取るときは `lock` が先。
    private let logLock = NSLock()
    private var logs: [String: LineLog] = [:]

    init(
        paths: JournalPaths, copies: URL, coordinator: any VaultCoordinator, tuning: StoreTuning, now: @escaping @Sendable () -> Int64,
        openFile: @escaping @Sendable (URL) throws -> any AppendFile, journalChanged: @escaping @Sendable (Int) -> Void,
        didWrite: @escaping @Sendable (String, String) -> Void
    ) {
        self.paths = paths; self.copies = copies; self.coordinator = coordinator; self.tuning = tuning; self.now = now
        self.openFile = openFile; self.journalChanged = journalChanged; self.didWrite = didWrite
        waiting = Files.decode([String: Waiting].self, from: paths.system.appending(path: "pending.json")) ?? [:]
    }

    func attach(_ vault: Vault?) { lock.withLock { self.vault = vault } }

    private func pendingURL(_ path: String) -> URL { paths.system.appending(path: "pending/" + path) }
    private func conflictURL(_ path: String) -> URL { paths.system.appending(path: "conflicts/" + path) }
    private func logURL(_ path: String) -> URL { paths.system.appending(path: "logs/" + path) }

    // MARK: 上書きするファイル

    /// 無ければ nil。
    public func read(_ path: String) throws -> Data? {
        try Files.check(path: path)
        return try lock.withLock { try readLocked(path) }
    }

    private func readLocked(_ path: String) throws -> Data? {
        if waiting[path] != nil, let data = try? Data(contentsOf: pendingURL(path)) { return data }
        // 自分のログは、ジャーナルの方が新しい。
        if let data = try? Data(contentsOf: logURL(path)) { return data }
        guard vault != nil else { return try? Data(contentsOf: copies.appending(path: path)) }
        return try fromVault(path)
    }

    private func fromVault(_ path: String) throws -> Data? {
        guard let vault else { throw StoreError.unavailable }
        let url = vault.system.appending(path: path), copy = copies.appending(path: path)
        guard Files.exists(url) else {
            Files.remove(copy)
            return nil
        }
        var out = Data()
        try coordinator.read(at: url, timeout: tuning.lockTimeout) { out = try Data(contentsOf: $0) }
        if (try? Data(contentsOf: copy)) != out { try? Files.write(out, to: copy) }
        return out
    }

    public func hash(of path: String) throws -> String? { try read(path).map(Digest.sha256Hex) }

    /// フォルダの中の名前（無ければ空）。
    public func list(_ directory: String) throws -> [String] {
        if !directory.isEmpty { try Files.check(path: directory) }
        return lock.withLock {
            func at(_ root: URL) -> [String] { Files.names(in: directory.isEmpty ? root : root.appending(path: directory)) }
            var out = Set(at(vault?.system ?? copies))
            out.formUnion(at(paths.system.appending(path: "logs")))
            let prefix = directory.isEmpty ? "" : directory + "/"
            for path in waiting.keys where path.hasPrefix(prefix) {
                if let name = path.dropFirst(prefix.count).split(separator: "/").first { out.insert(String(name)) }
            }
            return out.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        }
    }

    /// 丸ごと書き換える。読んだときから変わっていれば `StoreError.conflict`。
    /// - Parameter expectedHash: 読んだときの中身のハッシュ（`hash(of:)`）。新しく作るなら nil
    @discardableResult
    public func write(_ path: String, _ data: Data, expectedHash: String?) throws -> WriteResult {
        try Files.check(path: path)
        return try lock.withLock {
            guard try readLocked(path).map(Digest.sha256Hex) == expectedHash else { throw StoreError.conflict(path) }
            // もう待っているものがあれば、順番を守って同じ列に並べる。比べる相手は、最初に読んだときの Vault の中身のまま。
            if waiting[path] == nil {
                do {
                    try put(path, data, expectedHash: expectedHash)
                    return .written
                } catch let error as StoreError where error == .conflict(path) {
                    throw error
                } catch {
                    // ロックが取れない、Vault が使えない、など。
                }
            }
            let entry = waiting[path] ?? Waiting(expectedHash: expectedHash, queuedAt: now())
            try Files.write(data, to: pendingURL(path))
            waiting[path] = entry
            try saveWaiting()
            journalChanged(data.count)
            return .queued
        }
    }

    private func put(_ path: String, _ data: Data, expectedHash: String?) throws {
        guard let vault else { throw StoreError.unavailable }
        try coordinator.write(at: vault.system.appending(path: path), timeout: tuning.lockTimeout) { url in
            let current = Files.exists(url) ? try Data(contentsOf: url) : nil
            guard current.map(Digest.sha256Hex) == expectedHash else { throw StoreError.conflict(path) }
            try Files.write(data, to: url)
        }
        try? Files.write(data, to: copies.appending(path: path))
        didWrite(path, Digest.sha256Hex(data))
    }

    private func saveWaiting() throws { try Files.write(Files.encode(waiting), to: paths.system.appending(path: "pending.json")) }

    /// 待っている間に、ほかの書き手が変えていたもの。書けなかった自分の中身は `conflictedData` に残っている。
    public var conflicts: [String] { lock.withLock { Files.tree(paths.system.appending(path: "conflicts")) } }
    public func conflictedData(_ path: String) throws -> Data? {
        try Files.check(path: path)
        return try? Data(contentsOf: conflictURL(path))
    }
    /// どちらを残すか決まった後に呼ぶ。自分の方を残すなら、先に `write` で書く。
    public func discardConflict(_ path: String) throws {
        try Files.check(path: path)
        Files.remove(conflictURL(path))
    }

    // MARK: 端末ごとの追記ログ

    /// 1 行以上を足して fsync する。`data` は改行で終わること。
    ///
    /// 自分だけが書くファイル（`flows/bindings/<device_id>.jsonl` など）に使う。
    public func append(_ path: String, _ data: Data) throws {
        try Files.check(path: path)
        try logLock.withLock {
            let url = logURL(path)
            if logs[path] == nil {
                // 前の起動が書きかけで終わっていたら、そこを切り落としてから続ける。
                if let old = try? Data(contentsOf: url), !old.isEmpty, old.last != 0x0A {
                    try Files.write(old.prefix(old.lastIndex(of: 0x0A).map { $0 + 1 } ?? 0), to: url)
                }
                logs[path] = try LineLog(openFile(url))
            }
            try logs[path]!.append(data)
        }
        journalChanged(data.count)
    }

    // MARK: 移し替え

    func pending() -> (bytes: Int, since: Int64?) {
        lock.withLock {
            let ledger = Ledger.load(paths.systemLedger)
            var bytes = 0, since: [Int64] = []
            for (path, entry) in waiting {
                bytes += Files.size(pendingURL(path)) ?? 0
                since.append(entry.queuedAt)
            }
            for path in Files.tree(paths.system.appending(path: "logs")) {
                guard let stamp = Files.stamp(logURL(path)) else { continue }
                let rest = stamp.size - (ledger.entries[path]?.length ?? 0)
                if rest > 0 { bytes += rest; since.append(stamp.modified / 1000) }
            }
            return (bytes, since.min())
        }
    }

    /// 待っているファイルとログを Vault に移す。1 つが失敗しても、残りは続ける。
    func transfer(shouldStop: () -> Bool) throws {
        try lock.withLock {
            guard let vault else { throw StoreError.unavailable }
            var failure: (any Error)?
            for (path, entry) in waiting.sorted(by: { ($0.value.queuedAt, $0.key) < ($1.value.queuedAt, $1.key) }) {
                if shouldStop() { return }
                do {
                    let data = try Data(contentsOf: pendingURL(path))
                    do { try put(path, data, expectedHash: entry.expectedHash) } catch let error as StoreError where error == .conflict(path) {
                        // 同じ中身がもう入っているなら、前の回が控えを消す前に落ちただけ。
                        if try fromVault(path) != data { try Files.write(data, to: conflictURL(path)) }
                    }
                    waiting[path] = nil
                    try saveWaiting()
                    Files.remove(pendingURL(path))
                } catch { failure = error }
            }

            var ledger = Ledger.load(paths.systemLedger)
            defer { try? ledger.save(paths.systemLedger) }
            for path in Files.tree(paths.system.appending(path: "logs")) {
                if shouldStop() { return }
                do { try moveLog(path, vault, &ledger) } catch { failure = error }
            }
            if let failure { throw failure }
        }
    }

    private func moveLog(_ path: String, _ vault: Vault, _ ledger: inout Ledger) throws {
        let source = logURL(path), target = vault.system.appending(path: path)
        /// 書いている最中の行は含めない。
        func complete(_ data: Data) -> Data { data.prefix(data.lastIndex(of: 0x0A).map { $0 + 1 - data.startIndex } ?? 0) }
        var ours = complete(try Data(contentsOf: source))
        let known = ledger.entries[path]
        if let known, known.length == ours.count, Files.size(target) == ours.count { return }
        guard !ours.isEmpty else { return }
        try coordinator.write(at: target, timeout: tuning.lockTimeout) { url in
            let theirs = Files.exists(url) ? try Data(contentsOf: url) : Data()
            if let known, theirs.count == known.length, theirs.count < ours.count, Digest.sha256Hex(theirs) == known.sha256 {
                let file = try DiskAppendFile(url: url)
                try file.append(ours.subdata(in: theirs.count..<ours.count))
                try file.synchronize()
                return
            }
            if theirs == ours { return }
            // セグメントと違って、このログは起動をまたいで同じ名前を使い続ける。アプリを入れ直した後は、
            // 前に書いた分が Vault にだけあるので、それを前に足してから置き換える。
            let mine = Set(ours.split(separator: 0x0A))
            let missing = complete(theirs).split(separator: 0x0A).filter { !mine.contains($0) }
            if !missing.isEmpty {
                ours = try logLock.withLock {
                    // 待っている間に足された行も落とさない。
                    let merged = missing.reduce(into: Data()) { $0 += $1 + [0x0A] } + complete(try Data(contentsOf: source))
                    try Files.write(merged, to: source)
                    logs[path] = nil
                    return merged
                }
            }
            try Files.write(ours, to: url)
        }
        let hash = Digest.sha256Hex(ours)
        ledger.entries[path] = Ledger.Entry(length: ours.count, sha256: hash, journalSize: ours.count, movedAt: now())
        didWrite(path, hash)
    }
}
