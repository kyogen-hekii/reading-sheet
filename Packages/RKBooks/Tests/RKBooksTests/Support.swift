import Foundation
import RSFormat
import RSSearch
import XCTest
@testable import RKBooks

let fixtures = Bundle.module.url(forResource: "Fixtures", withExtension: nil)!

/// 配送の見本を写した、書き換えてよい Vault。
final class Vault {
    let root: URL
    var books: URL { root.appending(path: "books") }
    var folder: URL { books.appending(path: "b0042") }
    let search: SearchIndex

    init(empty: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appending(path: "rkbooks-" + UUID().uuidString)
        search = try SearchIndex(at: nil)
        try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
        if !empty { try FileManager.default.copyItem(at: fixtures.appending(path: "b0042"), to: folder) }
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func library() -> BookLibrary { BookLibrary(books: books, cache: root.appending(path: "cache"), search: search) }

    func file(_ path: String) -> URL { folder.appending(path: path) }
    func json(_ path: String) throws -> JSONValue { try JSONValue(parsing: Data(contentsOf: file(path))) }
    func write(_ path: String, _ text: String) throws {
        try FileManager.default.createDirectory(at: file(path).deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file(path))
    }
    func edit(_ path: String, _ change: (inout JSONValue) -> Void) throws {
        var value = try json(path)
        change(&value)
        try value.serialized().write(to: file(path))
    }
    func editLine(_ number: Int, rehash: Bool = true, _ change: (inout JSONValue) -> Void) throws {
        var lines = String(decoding: try Data(contentsOf: file("blocks.jsonl")), as: UTF8.self).components(separatedBy: "\n")
        var value = try JSONValue(parsing: lines[number - 1])
        change(&value)
        if rehash, let text = value["text"]?.stringValue { value.set(["sha256"], .string(Digest.sha256Hex(Data(text.utf8)))) }
        lines[number - 1] = String(decoding: try value.serialized(), as: UTF8.self)
        try write("blocks.jsonl", lines.joined(separator: "\n"))
    }

    /// 目録の大きさとハッシュを、今のファイルに合わせる。
    func seal(version: Int? = nil) throws {
        try edit("delivery.json") { manifest in
            for (i, f) in (manifest["files"]?.arrayValue ?? []).enumerated() {
                guard let path = f["path"]?.stringValue, let data = try? Data(contentsOf: file(path)) else { continue }
                manifest.set(["files", String(i), "sha256"], .string(Digest.sha256Hex(data)))
                manifest.set(["files", String(i), "bytes"], JSONValue(data.count))
            }
            if let version { manifest.set(["delivery_version"], JSONValue(version)) }
        }
    }
}

extension JSONValue {
    /// 場所を指して書き換える。`nil` を渡すと消す。配列は番号で指し、末尾の次を指すと足す。
    mutating func set(_ path: [String], _ value: JSONValue?) {
        guard let key = path.first else { return }
        let rest = Array(path.dropFirst())
        if var items = arrayValue, let i = Int(key) {
            if rest.isEmpty {
                if i == items.count { items.append(value!) } else if let value { items[i] = value } else { items.remove(at: i) }
            } else {
                items[i].set(rest, value)
            }
            self = .array(items)
        } else if var object = objectValue {
            if rest.isEmpty {
                object[key] = value
            } else {
                var child = object[key] ?? [:]
                child.set(rest, value)
                object[key] = child
            }
            self = .object(object)
        }
    }
}

extension DeliveryProblem {
    /// `error block.shape blocks.jsonl:3 type` の形（`delivery-cases.json`）
    var brief: String {
        [severity.rawValue, check.rawValue, file.map { $0 + (line.map { ":\($0)" } ?? "") }, path].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
    }
}
