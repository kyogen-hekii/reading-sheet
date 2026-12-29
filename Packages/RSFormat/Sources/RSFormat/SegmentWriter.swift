import Foundation

/// 追記専用のファイル。RSStore がファイル協調を挟むときと、試験で書き込みの失敗を起こすときに差し替える。
public protocol AppendFile: AnyObject {
    /// 今の長さ
    func length() throws -> UInt64
    func append(_ data: Data) throws
    /// fsync
    func synchronize() throws
    func truncate(to length: UInt64) throws
}

public final class DiskAppendFile: AppendFile {
    private let handle: FileHandle

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) {
            // 既にあれば消さない（withoutOverwriting）。
            try Data().write(to: url, options: .withoutOverwriting)
        }
        handle = try FileHandle(forWritingTo: url)
    }
    deinit { try? handle.close() }

    public func length() throws -> UInt64 { try handle.seekToEnd() }
    public func append(_ data: Data) throws {
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
    }
    public func synchronize() throws { try handle.synchronize() }
    public func truncate(to length: UInt64) throws { try handle.truncate(atOffset: length) }
}

/// 1 つのセグメント（ops と inkc の組）への追記（§4.20 の「書く順序」と「原子性」）。
///
/// 必ず「inkc に追記して fsync → 成功したら ops に追記して fsync」の順に書く。途中で落ちても残るのは、
/// どの op からも指されていないインクのレコードだけで、読むときに無視できる。
public final class SegmentWriter {
    private let makeOps: () throws -> AppendFile
    private let makeInk: () throws -> AppendFile
    private let header: InkHeader
    private var ops: Tail?
    private var ink: Tail?

    /// ファイルと、最後に fsync が成功した長さ。
    private struct Tail {
        let file: AppendFile
        var synced: UInt64
        var isDirty = false

        mutating func append(_ data: Data) throws {
            // 前の追記が失敗していたら、書きかけを切り落としてから足す。
            if isDirty { try file.truncate(to: synced) }
            isDirty = true
            try file.append(data)
            try file.synchronize()
            synced += UInt64(data.count)
            isDirty = false
        }
    }

    public init(
        header: InkHeader, ops: @escaping () throws -> AppendFile, ink: @escaping () throws -> AppendFile
    ) {
        self.header = header
        makeOps = ops
        makeInk = ink
    }

    /// 新しいセグメントに書く。`session` は起動ごと・書き先の切り替えごとに新しいものを使う。
    public convenience init(package: URL, device: String, session: String, created: Date = Date()) {
        self.init(
            header: InkHeader(device: device, session: session, created: Timestamp.local(created)),
            ops: { try DiskAppendFile(url: package.appending(path: "ops/\(device)/\(session).jsonl")) },
            ink: { try DiskAppendFile(url: package.appending(path: "ink/\(device)/\(session).inkc")) })
    }

    /// 投げたときは、`ops` は 1 つも残っていないものとして、同じ引数でやり直してよい。
    /// やり直しで同じストロークが inkc に 2 度入っても、`sid` で引くので害は無い。
    public func append(ops newOps: [Op], strokes: [StrokeRecord] = []) throws {
        let opsData = try Ops.encode(newOps)
        if !strokes.isEmpty {
            let inkData = try Ink.encode(strokes)
            if ink == nil {
                let file = try makeInk()
                ink = Tail(file: file, synced: try file.length())
            }
            try ink!.append(ink!.synced == 0 ? Ink.encode(header: header) + inkData : inkData)
        }
        guard !opsData.isEmpty else { return }
        if ops == nil {
            let file = try makeOps()
            ops = Tail(file: file, synced: try file.length())
        }
        try ops!.append(opsData)
    }
}
