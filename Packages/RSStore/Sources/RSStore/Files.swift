import Foundation
import RSFormat

/// ファイルが変わったかを、中身を読まずに見分けるための値。
struct FileStamp: Codable, Equatable, Sendable {
    var size: Int
    /// 更新日時（UNIX マイクロ秒）
    var modified: Int64
}

enum Files {
    static func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    static func isDirectory(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && directory.boolValue
    }

    static func stamp(_ url: URL) -> FileStamp? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path), let size = a[.size] as? NSNumber else { return nil }
        let date = (a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return FileStamp(size: size.intValue, modified: Int64((date * 1_000_000).rounded()))
    }

    static func size(_ url: URL) -> Int? { stamp(url)?.size }

    /// 隠しファイル（書きかけの一時ファイル、`.DS_Store`、取り寄せ前の `.名前.icloud`）を除いた名前。
    static func names(in directory: URL) -> [String] {
        allNames(in: directory).filter { !$0.hasPrefix(".") }
    }

    static func allNames(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
    }

    /// フォルダの中のすべてのファイル（相対パス）。
    static func tree(_ root: URL, prefix: String = "") -> [String] {
        names(in: root).flatMap { name -> [String] in
            let url = root.appending(path: name)
            return isDirectory(url) ? tree(url, prefix: prefix + name + "/") : [prefix + name]
        }
    }

    /// 一時ファイルに書いて fsync し、名前を変える。途中で落ちても、半端なファイルは見えない（§4.20「原子性」）。
    static func write(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appending(path: ".tmp-" + RSID.random(10))
        do {
            try data.write(to: temporary, options: .withoutOverwriting)
            let handle = try FileHandle(forUpdating: temporary)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary.path, url.path) == 0 else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
            }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    static func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }

    /// 同期されたファイルや画面から来る相対パスが、決めたフォルダの外を指さないことを確かめる。
    static func check(path: String) throws(StoreError) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.contains("\\"), !path.contains("\0"), parts.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else {
            throw .unsafePath(path)
        }
    }

    static func encode(_ value: some Encodable) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static func decode<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    /// `count` 行を飛ばした位置。行が足りなければ nil。
    static func offset(afterLines count: Int, in data: Data) -> Int? {
        if count == 0 { return 0 }
        return data.withUnsafeBytes { raw -> Int? in
            guard let base = raw.baseAddress else { return nil }
            var position = 0, lines = 0
            while position < raw.count {
                lines += 1
                guard let found = memchr(base + position, 0x0A, raw.count - position) else {
                    // 最後の行に改行がまだ無い
                    return lines == count ? raw.count : nil
                }
                position = UnsafeRawPointer(found) - base + 1
                if lines == count { return position }
            }
            return nil
        }
    }
}

/// 追記専用の小さなログ（交換ログ、`_system/` の端末ごとの記録）。失敗した書きかけは、次に書くときに切り落とす。
final class LineLog {
    private let file: any AppendFile
    private(set) var synced: UInt64
    private var isDirty = false

    init(_ file: any AppendFile) throws {
        self.file = file
        synced = try file.length()
    }

    func append(_ data: Data) throws {
        if isDirty { try file.truncate(to: synced) }
        isDirty = true
        try file.append(data)
        try file.synchronize()
        synced += UInt64(data.count)
        isDirty = false
    }
}
