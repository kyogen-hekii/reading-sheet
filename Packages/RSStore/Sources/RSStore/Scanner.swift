import Foundation
import RSFormat

/// 走査で見つけた変更（§3.4 の `scan()`）。
public struct ChangeSet: Equatable, Sendable {
    /// まだ取り込んでいない本
    public var newDeliveries: [DeliveryNotice] = []
    /// 取り込んだ後に、配送し直された本（§8.7）
    public var updatedDeliveries: [DeliveryNotice] = []
    /// ほかの書き手（別の端末・notectl・競合コピー）のログで、増えたか変わったもの
    public var foreignOps: [ForeignLog] = []
    public var systemFileChanges: [SystemFileChange] = []
    public var problems: [ScanProblem] = []
    public init() {}
    public var isEmpty: Bool { self == ChangeSet() }
}

public struct DeliveryNotice: Equatable, Sendable {
    public var bookID: String
    /// `books/<book_id>/`
    public var directory: URL
    public var version: Int
    /// 前に取り込んだ版。初めてなら nil
    public var previousVersion: Int?
    /// 目録にあるのに、まだ無いか大きさが違うファイル。空でなければ「受信中」。
    ///
    /// 走査では大きさまでしか見ない。ハッシュの照合は、そろった後に `RKBooks.validateDelivery` が行う。
    public var missing: [String]
    /// `delivery.json` のハッシュ
    public var hash: String
    public var isReceiving: Bool { !missing.isEmpty }
}

public struct ForeignLog: Equatable, Sendable {
    public var sheetID: UUID
    /// `<device_id>/<ファイル名から拡張子を除いたもの>`
    public var segment: String
}

public struct SystemFileChange: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case added, modified, removed }
    /// `_system/` からの相対パス
    public var path: String
    public var kind: Kind
}

public struct ScanProblem: Equatable, Sendable {
    public var path: String
    public var message: String
}

/// Vault の中を見て、前に見たときとの違いを出す。フォルダの監視はせず、前面に来たときと 60 秒ごとに呼ぶ（V-3）。
final class Scanner: @unchecked Sendable {
    private struct SystemEntry: Codable, Equatable {
        var stamp: FileStamp
        var sha256: String
    }
    private struct Delivered: Codable, Equatable {
        var version: Int
        var sha256: String
    }
    private struct Memory: Codable, Equatable {
        var deliveries: [String: Delivered] = [:]
        /// シート → パッケージの中のパス → 見たときの大きさと日時
        var logs: [String: [String: FileStamp]] = [:]
        /// nil なら、まだ 1 度も見ていない
        var system: [String: SystemEntry]?
    }

    private let file: URL
    private let paths: JournalPaths
    private let device: String
    private let index: PackageIndex
    private let coordinator: any VaultCoordinator
    private let timeout: Int64
    private let lock = NSLock()
    private var memory: Memory

    init(file: URL, paths: JournalPaths, device: String, index: PackageIndex, coordinator: any VaultCoordinator, timeout: Int64) {
        self.file = file; self.paths = paths; self.device = device; self.index = index; self.coordinator = coordinator; self.timeout = timeout
        memory = Files.decode(Memory.self, from: file) ?? Memory()
    }

    func scan(_ vault: Vault) -> ChangeSet {
        lock.withLock {
            var out = ChangeSet()
            let before = memory
            scanBooks(vault, &out)
            scanLibrary(vault, &out)
            scanSystem(vault, &out)
            if memory != before { save() }
            return out
        }
    }

    /// 取り込み終えた。同じ配送は、もう知らせない。
    func acknowledge(_ delivery: DeliveryNotice) {
        lock.withLock {
            memory.deliveries[delivery.bookID] = Delivered(version: delivery.version, sha256: delivery.hash)
            save()
        }
    }

    /// 自分が書いた `_system/` のファイルは、変更として知らせない。
    func noteOwnWrite(_ path: String, hash: String, vault: Vault) {
        lock.withLock {
            guard memory.system != nil, let stamp = Files.stamp(vault.system.appending(path: path)) else { return }
            memory.system![path] = SystemEntry(stamp: stamp, sha256: hash)
            save()
        }
    }

    /// 覚えられなくても、次に同じことを知らせるだけで済む。
    private func save() { try? Files.write(Files.encode(memory), to: file) }

    private func read(_ url: URL) -> Data? {
        var out: Data?
        try? coordinator.read(at: url, timeout: timeout) { out = try Data(contentsOf: $0) }
        return out
    }

    private func scanBooks(_ vault: Vault, _ out: inout ChangeSet) {
        for name in Files.names(in: vault.books) {
            let directory = vault.books.appending(path: name), file = directory.appending(path: "delivery.json")
            // 目録は最後に書かれる。まだ無いフォルダは、書いている途中。
            guard Files.exists(file) else { continue }
            func problem(_ message: String) { out.problems.append(ScanProblem(path: "books/\(name)/delivery.json", message: message)) }
            guard let data = read(file) else { problem("読めない"); continue }
            let hash = Digest.sha256Hex(data), known = memory.deliveries[name]
            if known?.sha256 == hash { continue }
            let issues = Schema.validate(data, kind: .delivery).filter { $0.severity == .error }
            guard issues.isEmpty, let json = try? JSONValue(parsing: data), let version = json["delivery_version"]?.intValue else {
                problem(issues.map(\.description).joined(separator: "、"))
                continue
            }
            guard json["book_id"]?.stringValue == name else { problem("book_id がフォルダの名前（\(name)）と違う"); continue }
            let missing = (json["files"]?.arrayValue ?? []).compactMap { entry -> String? in
                guard let path = entry["path"]?.stringValue else { return nil }
                return Files.size(directory.appending(path: path)) == entry["bytes"]?.intValue ? nil : path
            }
            let notice = DeliveryNotice(
                bookID: name, directory: directory, version: version, previousVersion: known?.version, missing: missing, hash: hash)
            if known == nil { out.newDeliveries.append(notice) } else { out.updatedDeliveries.append(notice) }
        }
    }

    private func scanLibrary(_ vault: Vault, _ out: inout ChangeSet) {
        var next: [String: [String: FileStamp]] = [:]
        for package in index.packages(in: vault) {
            let root = vault.library.appending(path: package.path), key = package.sheetID.rsString
            var ledger: Ledger?
            for device in Files.names(in: root.appending(path: "ops")) {
                for name in Files.names(in: root.appending(path: "ops/" + device)) where name.hasSuffix(".jsonl") {
                    let path = "ops/\(device)/\(name)"
                    if device == self.device {
                        // 自分が移したものは除く。競合コピーと、入れ直す前の自分のログは残る。
                        if Files.exists(paths.sheet(package.sheetID).appending(path: path)) { continue }
                        ledger = ledger ?? Ledger.load(paths.ledger(package.sheetID))
                        if ledger!.entries[path] != nil { continue }
                    }
                    guard let stamp = Files.stamp(root.appending(path: path)) else { continue }
                    if memory.logs[key]?[path] != stamp {
                        out.foreignOps.append(ForeignLog(sheetID: package.sheetID, segment: device + "/" + name.dropLast(6)))
                    }
                    next[key, default: [:]][path] = stamp
                }
            }
        }
        for (id, paths) in index.duplicates.sorted(by: { $0.key.rsString < $1.key.rsString }) {
            out.problems.append(ScanProblem(path: "library/" + paths[0], message: "同じシートがほかにもある（\(id.rsString)）: " + paths.dropFirst().joined(separator: "、")))
        }
        memory.logs = next
    }

    private func scanSystem(_ vault: Vault, _ out: inout ChangeSet) {
        var next: [String: SystemEntry] = [:]
        let own = Set(Files.tree(paths.system.appending(path: "logs")))
        for path in Files.tree(vault.system) where !path.hasPrefix("metrics/") && !own.contains(path) {
            let url = vault.system.appending(path: path), known = memory.system?[path]
            guard let stamp = Files.stamp(url) else { continue }
            if let known, known.stamp == stamp { next[path] = known; continue }
            guard let data = read(url) else {
                // 取り寄せ中。読めたときに知らせる。
                next[path] = known
                continue
            }
            let entry = SystemEntry(stamp: stamp, sha256: Digest.sha256Hex(data))
            next[path] = entry
            // 初めて見るときは、起動時にすべて読むので知らせない。
            guard memory.system != nil, known?.sha256 != entry.sha256 else { continue }
            out.systemFileChanges.append(SystemFileChange(path: path, kind: known == nil ? .added : .modified))
        }
        for path in (memory.system ?? [:]).keys.sorted() where next[path] == nil && !own.contains(path) {
            out.systemFileChanges.append(SystemFileChange(path: path, kind: .removed))
        }
        memory.system = next
    }
}
