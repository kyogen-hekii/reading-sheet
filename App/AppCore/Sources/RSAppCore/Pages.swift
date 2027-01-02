import Foundation
import RKTypeset
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// PDF 文書のページ 1 枚（§4.12）。
public struct DocPage: Equatable, Sendable, Identifiable {
    public enum Template: String, Sendable, CaseIterable { case blank, lined, grid, dots }
    public enum Source: Equatable, Sendable { case pdf(index: Int), blank(Template) }
    public var id: String
    /// 並びの分数インデックス（§4.6 の表: `page.*` は分数インデックス）
    public var order: String
    public var source: Source
    public var width: Double
    public var height: Double

    init?(_ page: Page) {
        let f = page.fields
        id = page.pid
        order = page.move?["order"]?.stringValue ?? f["order"]?.stringValue ?? page.pid
        switch f["kind"]?.stringValue {
        case "pdf": source = .pdf(index: f["src_index"]?.intValue ?? 0)
        case "blank": source = .blank(Template(rawValue: f["template"]?.stringValue ?? "") ?? .blank)
        default: return nil
        }
        let size = f["size"]?.arrayValue?.compactMap(\.doubleValue) ?? []
        width = size.count == 2 && size[0] > 0 ? size[0] : 595
        height = size.count == 2 && size[1] > 0 ? size[1] : 842
    }

    /// 消していないページを、並びの順に。
    public static func all(_ state: SheetState) -> [DocPage] {
        state.pages.compactMap(DocPage.init).sorted { $0.order != $1.order ? $0.order.utf8.lexicographicallyPrecedes($1.order.utf8) : $0.id < $1.id }
    }
}

/// ページの操作の op。
///
/// `page.add` の `after` は §4.12 のとおりに書く。ただし、`after` の指すページが消えると並びが決まらないので、
/// 並べるときは一緒に書く `order`（分数インデックス）を使う。
public enum PageOps {
    /// 取り込み直後の、PDF の全ページ。
    public static func importing(sizes: [(width: Double, height: Double)]) -> [OpBody] {
        var last: String?, previous: String?
        return sizes.enumerated().map { n, size in
            let order = FractionalIndex.between(last, nil) ?? (last ?? "a") + "5", pid = pdfPage(n)
            defer { last = order; previous = pid }
            return .pageAdd(pid: pid, fields: fields(after: previous, order: order, size: size, [("kind", "pdf"), ("src_index", RSFormat.JSONValue(n))]))
        }
    }
    /// 元の PDF の n 枚目（0 から）のページ ID。同じ PDF を 2 台で取り込んでも、同じページになる。
    public static func pdfPage(_ index: Int) -> String { "pg-src-\(index)" }

    /// 白紙を差し込む。大きさは、前のページに合わせる。
    public static func blank(_ template: DocPage.Template, after pid: String?, in pages: [DocPage], id: String = newID()) -> OpBody {
        let near = pages.first { $0.id == pid } ?? pages.first
        return .pageAdd(pid: id, fields: fields(after: pid, order: order(after: pid, in: pages), size: (near?.width ?? 595, near?.height ?? 842),
                                                [("kind", "blank"), ("template", .string(template.rawValue))]))
    }
    public static func move(_ pid: String, after target: String?, in pages: [DocPage]) -> OpBody? {
        guard pid != target else { return nil }
        let rest = pages.filter { $0.id != pid }
        return .pageMove(pid: pid, fields: JSONObject([("after", target.map(RSFormat.JSONValue.string) ?? .null), ("order", .string(order(after: target, in: rest)))]))
    }
    /// ページの中身の写し。書き込みは `Clipping` で写す。
    public static func copy(_ page: DocPage, in pages: [DocPage], id: String = newID()) -> OpBody {
        let kind: [(String, RSFormat.JSONValue)] = switch page.source {
        case .pdf(let n): [("kind", "pdf"), ("src_index", RSFormat.JSONValue(n))]
        case .blank(let t): [("kind", "blank"), ("template", .string(t.rawValue))]
        }
        return .pageAdd(pid: id, fields: fields(after: page.id, order: order(after: page.id, in: pages), size: (page.width, page.height), kind))
    }
    public static func newID() -> String { "pg-" + UUID().rsString }

    private static func fields(after: String?, order: String, size: (width: Double, height: Double), _ kind: [(String, RSFormat.JSONValue)]) -> JSONObject {
        JSONObject([("after", after.map(RSFormat.JSONValue.string) ?? .null), ("order", .string(order))] + kind + [("size", [.double(size.width), .double(size.height)])])
    }
    private static func order(after pid: String?, in pages: [DocPage]) -> String {
        let n = pid.flatMap { id in pages.firstIndex { $0.id == id } }
        let before = n.map { pages[$0].order }, next = n.map { $0 + 1 < pages.count ? pages[$0 + 1].order : nil } ?? (pid == nil ? pages.first?.order : nil)
        return FractionalIndex.between(before, next) ?? (before ?? pages.last?.order ?? "a") + "5"
    }
}

extension SheetComposer {
    /// PDF 文書を組む。リージョン＝ページで、紙の上の座標は元の PDF の pt と同じ。
    public func compose(pages state: SheetState, source: String, _ resources: ComposerResources, only: Set<String>? = nil, previous: ComposedSheet = ComposedSheet()) -> ComposedSheet {
        let pages = DocPage.all(state)
        var objects: [String: [SheetObject]] = [:], strokes: [String: [Stroke]] = [:]
        for object in state.objects { if let e = state.effectiveAnchor(ofObject: object.oid) { objects[e.rid, default: []].append(object) } }
        for stroke in state.strokes { if let e = state.effectiveAnchor(ofStroke: stroke.sid) { strokes[e.rid, default: []].append(stroke) } }
        var sheet = ComposedSheet(), scenes: [RegionScene] = []
        for (n, page) in pages.enumerated() {
            let title = String(n + 1)
            if let only, !only.contains(page.id), var old = previous.regions[page.id] {
                old.title = title
                sheet.regions[page.id] = old
            } else {
                sheet.regions[page.id] = compose(page, title, state, source, resources, objects[page.id] ?? [], strokes[page.id] ?? [])
            }
            scenes.append(sheet.regions[page.id]!.scene)
        }
        sheet.scene = SheetScene(regions: scenes, width: pages.map(\.width).max() ?? width, gap: styles.region.gap)
        return sheet
    }

    private func compose(_ page: DocPage, _ title: String, _ state: SheetState, _ source: String, _ resources: ComposerResources, _ objects: [SheetObject], _ strokes: [Stroke]) -> ComposedRegion {
        var frame = assembleRegion(RegionInput(rid: page.id), styles: styles, width: page.width, metrics: metrics)
        let empty = Rect(0, 0, page.width, 0)
        frame.width = page.width; frame.height = page.height
        frame.head = empty; frame.print = empty; frame.picks = empty; frame.margin = empty
        frame.free = Rect(0, 0, page.width, page.height)
        let pieces = Dictionary(uniqueKeysWithValues: objects.map { ($0.oid, art.draw($0, width: page.width)) })
        let placed = place(page.id, state, resources, objects, strokes, nil, frame, [:], pieces, [])

        var planes = PlaneList(under: paper(page, source))
        var spots: [ComposedRegion.Spot] = []
        for object in placed.scene.objects {
            guard let piece = placed.pieces[object.oid] else { continue }
            let moved = piece.offsetBy(object.frame.origin)
            planes = planes + moved.planes
            spots += moved.hotspots.map { .init(oid: object.oid, spot: $0) }
        }
        return ComposedRegion(scene: placed.scene, planes: planes, hotspots: spots, strokes: placed.strokes, waiting: placed.waiting, derived: [], title: title, issues: [])
    }

    private func paper(_ page: DocPage, _ source: String) -> [DisplayItem] {
        let full = Rect2D(0, 0, page.width, page.height), edge = DisplayItem.stroke(full, radius: 0, width: 0.5, dash: [], .rule)
        switch page.source {
        case .pdf(let n): return [.pdfPage(source: source, index: n, full), edge]
        case .blank(let template):
            let step = 20.0, rule = Paint.rule
            var out: [DisplayItem] = []
            let ys = Array(stride(from: step * 2, to: page.height - step, by: step)), xs = Array(stride(from: step, to: page.width - step / 2, by: step))
            switch template {
            case .blank: break
            case .lined: out += ys.map { .line([Point2D(step, $0), Point2D(page.width - step, $0)], width: 0.4, dash: [], arrow: false, rule) }
            case .grid:
                out += ys.map { .line([Point2D(0, $0), Point2D(page.width, $0)], width: 0.3, dash: [], arrow: false, rule) }
                out += xs.map { .line([Point2D($0, 0), Point2D($0, page.height)], width: 0.3, dash: [], arrow: false, rule) }
            // 点は、間をあけた太い点線 1 本で 1 行分を描く（点ごとに 1 項目にすると、1 ページで千を超える）
            case .dots: out += ys.map { .line([Point2D(step, $0), Point2D(page.width - step, $0)], width: 1, dash: [1, step - 1], arrow: false, rule) }
            }
            return out + [edge]
        }
    }
}

/// PDF の取り込みを止める理由（§4.12）。
public enum PDFImportFailure: Error, Equatable, Sendable {
    /// 原文が上限以上だった。GitHub の 100MiB 上限に余裕を持たせ、95MiB 未満だけを取り込む。
    case tooLarge(size: Int, limit: Int)

    public static let maximumSourceBytes = 95 * 1024 * 1024

    public static func check(size: Int) throws {
        if size >= maximumSourceBytes { throw tooLarge(size: size, limit: maximumSourceBytes) }
    }
}

/// `pdfdoc.json`（§4.12）。
public struct PDFDocManifest: Equatable, Sendable {
    public var id: String
    public var title: String
    public var sha256: String
    public var createdAt: String
    public init(title: String, sha256: String, createdAt: Date = Date()) {
        // 同じ PDF は、同じ文書になる（取り込みを 2 回しても増えない）。
        id = "pdf-" + sha256.prefix(16); self.title = title; self.sha256 = sha256; self.createdAt = Timestamp.local(createdAt)
    }
    public init?(json: RSFormat.JSONValue) {
        guard json["format"]?.stringValue == "rs-pdfdoc/1", let id = json["pdfdoc_id"]?.stringValue, let title = json["title"]?.stringValue,
              let sha = json["source"]?["sha256"]?.stringValue else { return nil }
        self.id = id; self.title = title; sha256 = sha; createdAt = json["created_at"]?.stringValue ?? ""
    }
    public var json: RSFormat.JSONValue {
        ["format": "rs-pdfdoc/1", "pdfdoc_id": .string(id), "title": .string(title),
         "source": ["file": "source.pdf", "sha256": .string(sha256)], "created_at": .string(createdAt)]
    }
}

/// 端末の中の PDF 文書。
///
/// 中の op の仕組みはシートと同じなので、`LocalSheetSession` で開く。RSFormat の `SheetPackage` は `sheet.json` が無いと
/// 開けないので、`pdfdoc.json` と並べて置く（要判断。NOTES-lane-a）。
extension JournalStore {
    public func documentURL(_ id: String) -> URL { root.appending(path: "pdfdocs").appending(path: id) }
    public func sourceURL(_ id: String) -> URL { documentURL(id).appending(path: "source.pdf") }

    public func documents() -> [PDFDocManifest] {
        let dir = root.appending(path: "pdfdocs")
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).compactMap(manifest).sorted { $0.createdAt > $1.createdAt }
    }
    public func manifest(_ id: String) -> PDFDocManifest? {
        (try? Data(contentsOf: documentURL(id).appending(path: "pdfdoc.json"))).flatMap { try? RSFormat.JSONValue(parsing: $0) }.flatMap(PDFDocManifest.init(json:))
    }

    /// PDF を取り込む。すでにあれば、それを開く。
    /// - Parameter sizes: 各ページの大きさ（pt）。PDF を読むのは iOS の側（RSPDF）
    @MainActor public func importDocument(_ data: Data, title: String, sizes: [(width: Double, height: Double)], device: String) async throws -> (PDFDocManifest, LocalSheetSession) {
        try PDFImportFailure.check(size: data.count)
        let made = PDFDocManifest(title: title, sha256: Digest.sha256Hex(data))
        let folder = documentURL(made.id)
        let known = manifest(made.id)
        if known == nil {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: sourceURL(made.id), options: .atomic)
            // 目録は最後に書く。これがあれば、元の PDF も揃っている。
            try made.json.prettyPrinted().write(to: folder.appending(path: "pdfdoc.json"), options: .atomic)
        }
        let session = try await openDocument(known ?? made, device: device)
        let have = Set(session.state.pages.map(\.pid))
        // ページが 1 枚も無いのは、取り込みの途中で落ちたとき。消したページを作り直さないように、そのときだけ入れる。
        if have.isEmpty, !session.canUndo {
            session.append(PageOps.importing(sizes: sizes), ink: [], group: .automatic)
            // 書き終えてから返す。呼んだ側がセッションを持たずに開き直しても、ページが失われないように。
            await session.flush()
        }
        return (known ?? made, session)
    }

    @MainActor public func openDocument(_ doc: PDFDocManifest, device: String) async throws -> LocalSheetSession {
        try await LocalSheetSession.open(at: documentURL(doc.id), manifest: SheetManifest(bookID: doc.id, title: doc.title, device: device), device: device)
    }
}
