import Foundation
import RSFormat

/// シート 1 枚分の移し替え（§4.20「移し替えの手順」）。時計と列は持たず、呼ばれたら 1 回だけ移す。
struct TransferEngine {
    struct Result: Equatable, Sendable {
        var movedBytes = 0
        /// 時間切れなどで残した分
        var remainingBytes = 0
    }
    private struct Item {
        var file: JournalFile
        /// 今回移す範囲。書きかけの末尾は含まない。
        var length: Int
        var known: Ledger.Entry?
        var pendingBytes: Int { file.kind.isAppendOnly ? max(0, length - (known?.length ?? 0)) : length }
    }

    let paths: JournalPaths
    let device: String
    let index: PackageIndex
    let coordinator: any VaultCoordinator
    let tuning: StoreTuning
    let now: @Sendable () -> Int64

    // MARK: 何が残っているか

    /// まだ移していない分。
    /// - Parameter active: 書いている最中のファイルの、fsync が済んだ長さ
    private func items(_ sheetID: UUID, active: [String: Int], ledger: Ledger, package: URL?) -> [Item] {
        let journal = paths.sheet(sheetID)
        // 長さは ops を先に見る。inkc はいつも ops より先に書くので、後から見た inkc には、その ops が指す実体が必ずある。
        return JournalFile.list(journal).reversed().compactMap { file -> Item? in
            let known = ledger.entries[file.path].flatMap { $0.purged ? nil : $0 }
            // 前に移したものが Vault で欠けたり短くなったりしていれば、ジャーナルから戻す。
            let isIntact = known.map { entry in package.map { Files.size($0.appending(path: file.path)) == entry.length } ?? true } ?? false
            let length: Int
            if file.kind.isAppendOnly {
                if let synced = active[file.path] {
                    length = synced
                } else if let known, known.journalSize == file.size {
                    length = known.length
                } else {
                    guard let data = try? Data(contentsOf: journal.appending(path: file.path)) else { return nil }
                    length = JournalFile.boundary(file.kind, data)
                }
                if length == 0 || (isIntact && known?.length == length) { return nil }
            } else {
                length = file.size
                if let known, isIntact {
                    if file.kind.isImmutable || file.kind == .manifest { return nil }
                    if known.length == length, hash(journal.appending(path: file.path)) == known.sha256 { return nil }
                }
            }
            return Item(file: file, length: length, known: known)
        }.reversed()
    }

    private func hash(_ url: URL) -> String? { (try? Data(contentsOf: url)).map(Digest.sha256Hex) }

    /// 残りの量と、いちばん古い移し残しの時刻。Vault が開いていなくても分かる。
    func pending(_ sheetID: UUID, active: [String: Int]) -> (bytes: Int, since: Int64?) {
        let items = items(sheetID, active: active, ledger: Ledger.load(paths.ledger(sheetID)), package: nil)
        let since = items.compactMap { Files.stamp(paths.sheet(sheetID).appending(path: $0.file.path))?.modified }.min().map { $0 / 1000 }
        return (items.reduce(0) { $0 + $1.pendingBytes }, since)
    }

    // MARK: 移す

    func transfer(_ sheetID: UUID, to vault: Vault, active: [String: Int], shouldStop: () -> Bool) throws -> Result {
        let ledgerURL = paths.ledger(sheetID)
        var ledger = Ledger.load(ledgerURL)
        let found = index.find(sheetID, in: vault)
        // 前に置いたのに無いのは、ユーザーが消したのかもしれない。黙って戻さない。
        if found == nil, ledger.entries["sheet.json"] != nil { throw StoreError.packageMissing(sheetID) }
        let items = items(sheetID, active: active, ledger: ledger, package: found)
        guard !items.isEmpty else { return Result() }

        let journal = paths.sheet(sheetID)
        let package: URL
        if let found { package = found } else {
            guard let manifest = try? SheetPackage(opening: journal).manifest else { throw StoreError.unknownSheet(sheetID) }
            // 同じ名前のフォルダがもうあるのは、ほかの端末が作ったシートの sheet.json がまだ届いていないとき。同じ所に書く。
            package = vault.library.appending(path: SheetPackage.directoryName(title: manifest.title, bookID: manifest.bookID))
            try FileManager.default.createDirectory(at: vault.library, withIntermediateDirectories: true)
        }

        var result = Result(), isSnapshotMoved = false
        // どの段で落ちても、控えの分は次に続きから、控えの無い分は中身を比べて直す。
        defer { try? ledger.save(ledgerURL) }
        try coordinator.write(at: package, timeout: tuning.lockTimeout) { package in
            for item in items {
                if shouldStop() { result.remainingBytes += item.pendingBytes; continue }
                let source = journal.appending(path: item.file.path), target = package.appending(path: item.file.path)
                let data = try Data(contentsOf: source).prefix(item.length)
                try put(Data(data), item, target)
                ledger.entries[item.file.path] = Ledger.Entry(
                    length: item.length, sha256: Digest.sha256Hex(Data(data)), journalSize: active[item.file.path] ?? item.file.size, movedAt: now())
                result.movedBytes += item.pendingBytes
                isSnapshotMoved = isSnapshotMoved || item.file.kind == .snapshot
            }
            if isSnapshotMoved { pruneSnapshots(package, journal, &ledger) }
        }
        return result
    }

    private func put(_ data: Data, _ item: Item, _ target: URL) throws {
        switch item.file.kind {
        case .manifest:
            // 作った後は変えない。ほかの端末が先に置いていれば、そちらを残す。
            if !Files.exists(target) { try Files.write(data, to: target) }
        case .ink, .ops, .exchange:
            guard let existing = try? Data(contentsOf: target) else { return try Files.write(data, to: target) }
            if existing == data { return }
            if let known = item.known, existing.count == known.length, known.length <= data.count, Digest.sha256Hex(existing) == known.sha256 {
                let file = try DiskAppendFile(url: target)
                try file.append(data.subdata(in: known.length..<data.count))
                try file.synchronize()
                return
            }
            // 前回の書きかけ、同期による巻き戻りなど。ジャーナルの中身で置き換える。
            try salvage(existing, data, item, target)
            try Files.write(data, to: target)
        case .asset, .edition, .snapshot, .view:
            if item.file.kind.isImmutable, let existing = try? Data(contentsOf: target), existing == data { return }
            try Files.write(data, to: target)
        }
    }

    /// Vault の側にだけある記録は、置き換える前に別の名前で残す。
    ///
    /// 設計は「中身はすべてジャーナルにある」としているが、端末をバックアップから戻した後は、Vault の方が進んでいる（NOTES）。
    /// 読む側は競合コピーと同じ扱いで拾い、`id` と `sid` で重なりを除く。
    private func salvage(_ existing: Data, _ data: Data, _ item: Item, _ target: URL) throws {
        let hasMore: Bool
        if item.file.kind == .ink {
            let ours = Set(Ink.read(data).strokes.map(\.record.sid))
            hasMore = Ink.read(existing).strokes.contains { !ours.contains($0.record.sid) }
        } else {
            let ours = Set(data.split(separator: 0x0A))
            // 改行で終わっていない末尾は書きかけなので数えない。
            let complete = existing.prefix((existing.lastIndex(of: 0x0A).map { $0 + 1 - existing.startIndex }) ?? 0)
            hasMore = complete.split(separator: 0x0A).contains { !ours.contains($0) }
        }
        guard hasMore else { return }
        let name = target.deletingPathExtension().lastPathComponent + "-kept-" + Digest.sha256Hex(existing).prefix(8)
        try Files.write(existing, to: target.deletingLastPathComponent().appending(path: name + "." + target.pathExtension))
    }

    /// 自分のデバイスの新しい 2 個だけを残す（§4.16）。ほかの端末のものには触らない。
    private func pruneSnapshots(_ package: URL, _ journal: URL, _ ledger: inout Ledger) {
        let directory = "snapshots/" + device
        let names = Set([package, journal].flatMap { Files.names(in: $0.appending(path: directory)) }).filter { $0.hasSuffix(".json") }
        for name in names.sorted(by: { $1.utf8.lexicographicallyPrecedes($0.utf8) }).dropFirst(tuning.checkpointsKept) {
            for root in [package, journal] { Files.remove(root.appending(path: directory + "/" + name)) }
            ledger.entries[directory + "/" + name] = nil
        }
    }

    // MARK: ジャーナルの片付け

    /// 消してよいもの: 区切り済みで、すべて移し終えている。
    private func finished(_ sheetID: UUID, active: [String: Int], ledger: Ledger) -> [(path: String, entry: Ledger.Entry, size: Int)] {
        JournalFile.list(paths.sheet(sheetID)).compactMap { file in
            guard file.kind != .manifest, active[file.path] == nil, let entry = ledger.entries[file.path], !entry.purged,
                entry.journalSize == file.size
            else { return nil }
            return (file.path, entry, file.size)
        }
    }

    /// 移してから 14 日たったものを消す。全体が上限を超えていれば、移し終えたものを古い順に、日数を待たずに消す（§4.20）。
    /// 移していないものは、どちらの場合も消さない。
    /// - Returns: 消したバイト数
    @discardableResult
    func clean(_ sheets: [(id: UUID, active: [String: Int])], vault: Vault) -> Int {
        var ledgers: [UUID: Ledger] = [:]
        var candidates: [(sheet: UUID, path: String, entry: Ledger.Entry, size: Int)] = []
        for sheet in sheets {
            let ledger = Ledger.load(paths.ledger(sheet.id))
            ledgers[sheet.id] = ledger
            candidates += finished(sheet.id, active: sheet.active, ledger: ledger).map { (sheet.id, $0.path, $0.entry, $0.size) }
        }
        candidates.sort { ($0.entry.movedAt, $0.path) < ($1.entry.movedAt, $1.path) }
        guard let oldest = candidates.first else { return 0 }
        var total = Files.tree(paths.root).reduce(0) { $0 + (Files.size(paths.root.appending(path: $1)) ?? 0) }
        let limit = now() - tuning.journalRetention
        guard oldest.entry.movedAt <= limit || total > tuning.journalCapacity else { return 0 }

        let packages = Dictionary(index.packages(in: vault).map { ($0.sheetID, vault.library.appending(path: $0.path)) }, uniquingKeysWith: { a, _ in a })
        var freed = 0
        for item in candidates where item.entry.movedAt <= limit || total > tuning.journalCapacity {
            let source = paths.sheet(item.sheet).appending(path: item.path)
            // 消す直前に、Vault の中身と一致することをもう一度確かめる。
            guard let target = packages[item.sheet]?.appending(path: item.path), let ours = try? Data(contentsOf: source),
                ours.count >= item.entry.length
            else { continue }
            var theirs: Data?
            try? coordinator.read(at: target, timeout: tuning.lockTimeout) { theirs = try? Data(contentsOf: $0) }
            guard theirs == ours.prefix(item.entry.length) else { continue }
            ledgers[item.sheet]!.entries[item.path]!.purged = true
            // 控えを先に書く。逆の順で落ちると、消したものを「欠けている」と取り違える。
            guard (try? ledgers[item.sheet]!.save(paths.ledger(item.sheet))) != nil else { continue }
            Files.remove(source)
            total -= item.size
            freed += item.size
        }
        return freed
    }
}
