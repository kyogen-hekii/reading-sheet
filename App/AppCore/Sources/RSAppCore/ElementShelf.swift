import Foundation
import RSCanvasCore
import RSFormat

/// 要素（個人のクリップ棚。§5.9、`_system/elements/`）。選んだものを保存しておいて、どのシートにも挿入する。
///
/// 1 つが 1 フォルダ: `element.json`（置き方）、`ink.inkc`（線の実体。シートの中と同じ形式）、`assets/`、`thumb.png`。
public struct ElementShelf: Sendable {
    public static let schema = "rs-element/1"
    public struct Entry: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var createdAt: String
    }
    public enum Failure: Error { case unreadable }

    public let root: URL
    public init(system: URL) { root = system.appending(path: "elements", directoryHint: .isDirectory) }
    private func folder(_ id: String) -> URL { root.appending(path: id, directoryHint: .isDirectory) }

    /// 新しい順。読めないものは飛ばす。
    public func list() -> [Entry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.compactMap { id in
            guard !id.hasPrefix("."), let json = try? read(id) else { return nil }
            return Entry(id: id, name: json["name"]?.stringValue ?? id, createdAt: json["created_at"]?.stringValue ?? "")
        }.sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
    }
    private func read(_ id: String) throws -> JSONValue { try JSONValue(parsing: Data(contentsOf: folder(id).appending(path: "element.json"))) }

    /// - Parameter assets: 中身が使うアセットのファイル
    @discardableResult public func save(_ clip: Clipping, name: String, picture: Data?, assets: [String: URL], id: String = RSID.dated("el"), now: Date = Date()) throws -> Entry {
        let fm = FileManager.default, made = Timestamp.local(now)
        // 書きかけのフォルダが一覧に出ないように、別の名前で作ってから移す。
        let draft = root.appending(path: "." + id, directoryHint: .isDirectory)
        try? fm.removeItem(at: draft)
        try fm.createDirectory(at: draft.appending(path: "assets"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: draft) }
        for (sha, url) in assets { try fm.copyItem(at: url, to: draft.appending(path: "assets/\(sha).\(url.pathExtension)")) }
        try (Ink.encode(header: InkHeader(device: "element", session: id, created: made)) + Ink.encode(clip.ink.map(\.record))).write(to: draft.appending(path: "ink.inkc"))
        if let picture { try picture.write(to: draft.appending(path: "thumb.png")) }
        try clip.json(name: name, created: made).prettyPrinted().write(to: draft.appending(path: "element.json"))
        try fm.moveItem(at: draft, to: folder(id))
        return Entry(id: id, name: name, createdAt: made)
    }
    public func load(_ id: String) throws -> Clipping {
        let ink = try Ink.read(Data(contentsOf: folder(id).appending(path: "ink.inkc"))).strokes.map(\.record)
        guard let clip = Clipping(json: try read(id), records: ink) else { throw Failure.unreadable }
        return clip
    }
    public func picture(of id: String) -> URL { folder(id).appending(path: "thumb.png") }
    public func asset(_ sha: String, of id: String) -> URL? {
        let at = folder(id).appending(path: "assets", directoryHint: .isDirectory)
        return ((try? FileManager.default.contentsOfDirectory(atPath: at.path)) ?? []).first { $0.hasPrefix(sha + ".") }.map { at.appending(path: $0) }
    }
    public func rename(_ id: String, _ name: String) throws {
        guard case .object(var o) = try read(id) else { throw Failure.unreadable }
        o["name"] = .string(name)
        try JSONValue.object(o).prettyPrinted().write(to: folder(id).appending(path: "element.json"), options: .atomic)
    }
    public func delete(_ id: String) throws { try FileManager.default.removeItem(at: folder(id)) }
}

extension Clipping {
    func json(name: String, created: String) -> JSONValue {
        func numbers(_ v: [Double]) -> JSONValue { .array(v.map(JSONValue.double)) }
        func box(_ r: Rect2D) -> JSONValue { numbers([r.x, r.y, r.width, r.height]) }
        return [
            "schema": .string(ElementShelf.schema), "name": .string(name), "created_at": .string(created), "size": numbers([width, height]),
            // `ink.inkc` の並びと同じ順。
            "ink": .array(ink.map { ["sid": .string($0.record.sid.rsString), "origin": numbers([$0.origin.x, $0.origin.y]), "bounds": box($0.bounds), "tags": JSONValue(strings: $0.tags)] }),
            "objects": .array(objects.map { ["kind": .string($0.kind), "frame": box($0.frame), "size": numbers($0.size), "props": .object($0.props)] }),
        ]
    }
    init?(json: JSONValue, records: [StrokeRecord]) {
        func numbers(_ v: JSONValue?, _ count: Int? = nil) -> [Double]? {
            guard let a = v?.arrayValue?.compactMap(\.doubleValue), count == nil || a.count == count else { return nil }
            return a
        }
        func box(_ v: JSONValue?) -> Rect2D? { numbers(v, 4).map { Rect2D($0[0], $0[1], $0[2], $0[3]) } }
        guard json["schema"]?.stringValue == ElementShelf.schema, let size = numbers(json["size"], 2) else { return nil }
        let bySID = Dictionary(records.map { ($0.sid, $0) }, uniquingKeysWith: { a, _ in a })
        width = size[0]; height = size[1]
        ink = (json["ink"]?.arrayValue ?? []).compactMap { v in
            guard let r = v["sid"]?.stringValue.flatMap(UUID.init(rsString:)).flatMap({ bySID[$0] }), let o = numbers(v["origin"], 2), let b = box(v["bounds"]) else { return nil }
            return Ink(record: r, origin: Point2D(o[0], o[1]), bounds: b, tags: v["tags"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        }
        objects = (json["objects"]?.arrayValue ?? []).compactMap { v in
            guard let kind = v["kind"]?.stringValue, let f = box(v["frame"]), let props = v["props"]?.objectValue else { return nil }
            return Object(kind: kind, frame: f, size: numbers(v["size"]) ?? [], props: props)
        }
        guard !ink.isEmpty || !objects.isEmpty else { return nil }
    }
}
