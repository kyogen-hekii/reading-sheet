import Foundation

/// sheet.json（rs-sheet/1）。作った後は変えない識別情報。
public struct SheetManifest: Equatable, Sendable {
    public static let format = "rs-sheet/1"

    public struct Geometry: Equatable, Sendable {
        public var unit = "pt"
        public var width: Double = 595
        public var margin: Double = 28
        public var pageHeight: Double = 842
        public init() {}
    }

    public var formatVersion = SheetManifest.format
    public var minReader = SheetManifest.format
    public var sheetID: UUID
    public var bookID: String
    public var createdAt: String
    public var createdBy: String
    public var geometry = Geometry()
    public var title: String
    public var extra = JSONObject()

    /// - Parameter device: 作ったデバイスの ID
    public init(bookID: String, title: String, device: String, createdAt: Date = Date()) {
        sheetID = RSID.sheet(bookID: bookID)
        self.bookID = bookID
        self.createdAt = Timestamp.local(createdAt)
        createdBy = device
        self.title = title
    }

    /// 大版が合わなければ、読み取り専用で開く（§4.18）。
    public var isSupported: Bool { formatVersion == Self.format && minReader == Self.format }

    public init(json value: JSONValue) throws(FieldError) {
        var r = try FieldReader(value)
        formatVersion = try r.string("format")
        minReader = try r.optionalString("min_reader") ?? formatVersion
        sheetID = try r.uuid("sheet_id")
        bookID = try r.string("book_id")
        createdAt = try r.string("created_at")
        createdBy = try r.string("created_by")
        var g = FieldReader(try r.object("geometry"), at: "geometry")
        geometry.unit = try g.string("unit")
        geometry.width = try g.double("width")
        geometry.margin = try g.double("margin")
        geometry.pageHeight = try g.double("page_height")
        title = try r.optionalString("title") ?? ""
        extra = r.rest
    }

    public var json: JSONValue {
        var o: JSONObject = [
            "format": .string(formatVersion), "min_reader": .string(minReader), "sheet_id": .string(sheetID.rsString),
            "book_id": .string(bookID), "created_at": .string(createdAt), "created_by": .string(createdBy),
            "geometry": [
                "unit": .string(geometry.unit), "width": .double(geometry.width), "margin": .double(geometry.margin),
                "page_height": .double(geometry.pageHeight),
            ],
            "title": .string(title),
        ]
        o.appendMissing(from: extra)
        return .object(o)
    }
}

public enum PackageError: Error, Equatable, Sendable {
    /// sheet.json が無い。
    case notASheet
    /// 同じ `eid` の、中身の違う版がもうある。版は書き換えない（§4.9）。
    case editionExists(String)
    case editionMissing(String)
    /// ファイル名に使えない ID。
    case unsafeName(String)
    case invalid([Issue])
}

/// シートのパッケージ（§4.4）の読み書き。
///
/// ここが持つのは形式だけで、置き場所・ファイル協調・フラッシュの時期・キャッシュは RSStore が持つ。
public struct SheetPackage: Sendable {
    public let url: URL
    public let manifest: SheetManifest

    /// 開く。
    public init(opening url: URL) throws {
        self.url = url
        guard let data = try? Data(contentsOf: url.appending(path: "sheet.json")) else { throw PackageError.notASheet }
        manifest = try SheetManifest(json: try JSONValue(parsing: data))
    }

    /// 無ければ作り、あればそれを開く（冪等）。
    public static func ensure(at url: URL, manifest: SheetManifest) throws -> SheetPackage {
        let file = url.appending(path: "sheet.json")
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try manifest.json.prettyPrinted().write(to: file, options: .atomic)
        }
        return try SheetPackage(opening: url)
    }

    /// `<書名> [<book_id>].sheet`。書名は Windows で使えない文字を置き換え、80 文字以内に切る（§4.2）。
    public static func directoryName(title: String, bookID: String) -> String {
        let forbidden = Set("<>:\"/\\|?*")
        var name = String(title.map { c in
            forbidden.contains(c) || c.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } ? "_" : c
        }.prefix(80))
        while let last = name.last, last == "." || last == " " { name.removeLast() }
        while name.first == " " { name.removeFirst() }
        // 予約名（CON など）は、後ろに「 [book_id].sheet」が付くので単独では現れないが、拡張子の前だけを見る実装に備える。
        let stem = name.split(separator: ".", omittingEmptySubsequences: false).first.map { $0.uppercased() } ?? ""
        let reserved = ["CON", "PRN", "AUX", "NUL"] + (1...9).flatMap { ["COM\($0)", "LPT\($0)"] }
        if reserved.contains(stem) { name = "_" + name }
        return (name.isEmpty ? "_" : name) + " [\(bookID)].sheet"
    }

    // MARK: 操作ログ

    public struct OpsFile: Sendable {
        /// `<device_id>/<ファイル名から拡張子を除いたもの>`
        public var segment: String
        public var url: URL
    }

    /// ops のファイル。iCloud の競合コピー（「 2」の付いたもの）も含む。
    public func opsFiles() -> [OpsFile] {
        files(in: "ops", ext: "jsonl").map { OpsFile(segment: $0.device + "/" + $0.stem, url: $0.url) }
    }

    private func files(in directory: String, ext: String) -> [(device: String, stem: String, url: URL)] {
        let root = url.appending(path: directory)
        var out: [(String, String, URL)] = []
        for device in names(in: root) {
            for file in names(in: root.appending(path: device)) where file.hasSuffix("." + ext) && !file.hasPrefix(".") {
                out.append((device, String(file.dropLast(ext.count + 1)), root.appending(path: device).appending(path: file)))
            }
        }
        return out
    }

    private func names(in directory: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted(by: utf8Less)
    }

    public struct LoadedOps: Sendable {
        public var ops: [Op] = []
        /// 読めなかった行（セグメントと理由）。
        public var issues: [(segment: String, issue: OpsSegment.Issue)] = []
        /// セグメントごとの反映した位置。チェックポイントの `upto` に使う。
        public var positions: [String: Snapshot.Position] = [:]
    }

    /// 全デバイスの op を集める。競合コピーと重なった op は `id` で 1 つにする。
    public func loadOps() throws -> LoadedOps {
        var out = LoadedOps()
        var seen: Set<String> = []
        for file in opsFiles() {
            let segment = Ops.read(try Data(contentsOf: file.url))
            for op in segment.ops where seen.insert(op.id).inserted { out.ops.append(op) }
            out.issues += segment.issues.map { (file.segment, $0) }
            let groupMax = segment.ops.compactMap { $0.grp.flatMap(ScopedID.init) }.filter { $0.kind == .userGroup }.map(\.number).max()
            out.positions[file.segment] = Snapshot.Position(lines: segment.lines, groupMax: groupMax ?? 0)
        }
        return out
    }

    // MARK: インク

    public struct LoadedInk: Sendable {
        public var records: [UUID: StrokeRecord] = [:]
        /// `ink.add` はあるが、実体がまだ届いていないストローク。描かずに待ち、次の走査で探し直す（§4.16）。
        public var waiting: Set<UUID> = []
    }

    /// ストロークの実体を `sid` で引く。まず `chunk` の示すファイルを見て、無ければほかの inkc を探す。
    public func loadInk(for strokes: [Stroke]) throws -> LoadedInk {
        var out = LoadedInk()
        var remaining = Set(strokes.map(\.sid))
        let hinted = Set(strokes.map(\.chunk))
        let all = files(in: "ink", ext: "inkc").map { (path: "ink/\($0.device)/\($0.stem).inkc", url: $0.url) }
        for file in all.filter({ hinted.contains($0.path) }) + all.filter({ !hinted.contains($0.path) }) {
            if remaining.isEmpty { break }
            for located in Ink.read(try Data(contentsOf: file.url)).strokes where remaining.contains(located.record.sid) {
                remaining.remove(located.record.sid)
                out.records[located.record.sid] = located.record
            }
        }
        out.waiting = remaining
        return out
    }
}
