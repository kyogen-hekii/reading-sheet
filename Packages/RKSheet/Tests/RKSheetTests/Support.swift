import Foundation
import RSFormat
import RSStore
import Testing

@testable import RKSheet

let book = "b0042"
let sheetID = RSID.sheet(bookID: book)
/// 試験の中の「今」（2026-12-30T00:00:00Z）
let start: Int64 = 1_798_588_800_000
let second: Int64 = 1000
let hour: Int64 = 3_600_000

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64
    init(_ ms: Int64 = start) { value = ms }
    var ms: Int64 { lock.withLock { value } }
    func advance(_ ms: Int64) { lock.withLock { value += ms } }
}

// MARK: 本

func outline(_ chapters: Int = 3) -> BookOutline {
    BookOutline(bookID: book, title: "定量分析", chapters: (1...chapters).map { .init(id: String(format: "ch%02d", $0), title: "第\($0)章") })
}

/// `book.json`（§8.3）
func bookJSON(_ id: String = book, title: String = "定量分析", chapters: [Int] = [1, 2, 3]) -> JSONValue {
    [
        "format": "kocr-note/1", "book_id": .string(id), "title": .string(title), "authors": [], "source_type": "pdf", "lang": "ja",
        "capture": ["first_seq": 1, "last_seq": 100], "figures": [],
        "chapters": .array(chapters.map { n in
            [
                "chapter_id": .string(String(format: "ch%02d", n)), "index": JSONValue(n), "title": .string("第\(n)章"),
                "seq_start": JSONValue(n * 10), "seq_end": JSONValue(n * 10 + 9),
            ]
        }),
    ]
}

func at(_ key: String) -> SourceRef { .block(book: book, key: key) }
func fig(_ id: String) -> SourceRef { .figure(book: book, id: id) }

/// 1 章に 10 ブロック（`<章>1-0` 〜 `<章>1-9`）と、図が 1 つある本。
struct SampleBook: BookSource {
    let outline = BookOutline(bookID: book, title: "定量分析", chapters: ["ch01", "ch02", "ch03"].map { .init(id: $0, title: "題" + $0) })
    func passage(_ ref: SourceRef) -> BookPassage? { all.first { $0.ref == ref } }
    func neighbors(of ref: SourceRef, count: Int) -> (before: [BookPassage], after: [BookPassage]) {
        guard let i = all.firstIndex(where: { $0.ref == ref }) else { return ([], []) }
        return (Array(all[max(0, i - count)..<i]), Array(all[(i + 1)..<min(all.count, i + 1 + count)]))
    }
    func figure(_ ref: SourceRef) -> BookFigure? { outline.chapters.flatMap { figures(inChapter: $0.id) }.first { $0.ref == ref } }
    func passages(inChapter id: String) -> [BookPassage] {
        guard let n = Int(id.dropFirst(2)) else { return [] }
        return (0..<10).map { BookPassage(at("\(n)1-\($0)"), "\(n)章の\($0)番目の文。" + ($0 == 4 ? "飽和蒸気圧とは限界の圧力。" : "")) }
    }
    func figures(inChapter id: String) -> [BookFigure] {
        guard let n = Int(id.dropFirst(2)) else { return [] }
        return [BookFigure(
            fig("f00\(n)1-1"), caption: "図\(n) 容器", internalText: "気体", place: at("\(n)1-5"), image: URL(filePath: "/books/f00\(n)1-1.png"))]
    }
    func chapterID(of ref: SourceRef) -> String? {
        outline.chapters.first { c in passages(inChapter: c.id).contains { $0.ref == ref } || figures(inChapter: c.id).contains { $0.ref == ref } }?.id
    }
    func search(_ query: String, chapter: String?, limit: Int) throws -> [BookPassage] {
        Array(outline.chapters.filter { chapter == nil || $0.id == chapter }.flatMap { passages(inChapter: $0.id) }.filter { $0.text.contains(query) }.prefix(limit))
    }
    private var all: [BookPassage] { outline.chapters.flatMap { passages(inChapter: $0.id) } }
}

// MARK: 版

func printJSON(_ eid: String, in rid: String = "r-ch01", unused: [UUID] = [], _ blocks: [JSONValue]) -> JSONValue {
    [
        "format": "rs-print/1", "eid": .string(eid), "rid": .string(rid),
        "sections": [["sid": "s1", "head": ["num": "1", "text": "蒸気圧"], "blocks": .array(blocks)]],
        "unused": .array(unused.map { .string("pick:" + $0.rsString) }),
    ]
}
func block(_ bid: String, _ kind: String = "p", _ text: String = "", src: [SourceRef] = [], lineage: [SourceRef] = [], _ more: JSONObject = [:]) -> JSONValue {
    var o: JSONObject = ["bid": .string(bid), "k": .string(kind), "smd": .string(text.isEmpty ? bid + "の文" : text)]
    if !src.isEmpty { o["src"] = JSONValue(strings: src.map(\.description)) }
    if !lineage.isEmpty { o["lineage"] = JSONValue(strings: lineage.map(\.description)) }
    for m in more.members { o[m.key] = m.value }
    return .object(o)
}

// MARK: 状態

func inBand(_ rid: String = "r-ch01", _ band: Anchor.Band = .picks, _ x: Double = 0, _ y: Double = 0) -> Anchor {
    Anchor(.region(rid: rid, band: band, x: x, y: y, eid: nil))
}
func onBlock(_ eid: String, _ bid: String, _ rid: String = "r-ch01") -> Anchor { Anchor(.block(rid: rid, eid: eid, bid: bid, dx: 0, dy: 0, figure: nil)) }

/// ファイルを使わずに、シートの状態と版を組み立てる。
final class Desk {
    let clock: Clock
    var author: OpAuthor
    var state = SheetState()
    var prints: [String: PrintIndex] = [:]
    var metas: [String: EditionMeta] = [:]
    private(set) var log: [Op] = []

    init(chapters: Int = 3, clock: Clock = Clock(), device: String = "ipad-3fa1c2d0") {
        self.clock = clock
        author = OpAuthor(clock: HLC(device: device, now: { clock.ms }), session: "20261230T091203-k3x9")
        write(SheetStructure.missingRegions(outline(chapters), in: state), automatic: true)
    }
    var model: SheetModel { SheetModel(sheetID: sheetID, state: state, prints: prints) }
    var facts: SheetFacts { model.facts { self.metas[$0] } }

    /// 1 回の行為として書く。
    @discardableResult
    func write(_ bodies: [OpBody], automatic: Bool = false) -> String {
        clock.advance(second)
        let group = automatic ? author.beginAutomaticGroup() : author.beginGroup()
        for body in bodies {
            let op = author.op(body, grp: group, lap: state.currentLap?.number)
            state.merge(op)
            log.append(op)
        }
        return group
    }

    @discardableResult
    func pick(_ text: String = "語", _ src: SourceRef = at("11-1"), kind: String = "term", rid: String = "r-ch01", _ more: JSONObject = [:]) -> UUID {
        var props: JSONObject = ["pk": .string(kind), "src": .string(src.description), "text": .string(text), "state": "new"]
        for m in more.members { props[m.key] = m.value }
        return add("pick", inBand(rid), props)
    }
    /// 問答か結論のカード。場所は `insertPosition` で決める。
    @discardableResult
    func card(_ targets: [SourceRef], in rid: String = "r-ch01", kind: String = "qa", thread: String? = nil, _ more: JSONObject = [:]) -> UUID {
        let oid = UUID(), place = model.placement(at: model.insertPosition(for: targets, in: rid), geometry: .init())
        var props: JSONObject = kind == "concl"
            ? ["smd": "結論", "state": "kept"] : ["q": ["text": "これ何"], "a": ["smd": "答え", "state": "done"], "vis": "shown"]
        if kind == "concl" {
            props.put("target", targets.first.map { .string($0.description) })
        } else {
            props["targets"] = .array(targets.map { ["kind": "x", "ref": .string($0.description)] })
        }
        props.put("thread", thread.map(JSONValue.string))
        for m in more.members { props[m.key] = m.value }
        let add = OpBody.objAdd(ObjectAdd(oid: oid, kind: kind, rid: place.rid, anchor: place.anchor, size: place.size, z: place.z, props: props))
        write([add] + [place.insertOp(oid: oid, kind: kind)].compactMap { $0 })
        return oid
    }
    @discardableResult
    func add(_ kind: String, _ anchor: Anchor, _ props: JSONObject = [:], size: [Double] = [100, 50]) -> UUID {
        let oid = UUID()
        write([.objAdd(ObjectAdd(oid: oid, kind: kind, rid: anchor.rid ?? "r-ch01", anchor: anchor, size: size, z: "a0", props: props))])
        return oid
    }
    func set(_ oid: UUID, _ values: JSONObject) { write([.objSet(oid: oid, set: values)]) }
    func ink(_ anchor: Anchor) -> UUID {
        let sid = UUID()
        write([.inkAdd(InkAdd(sid: sid, chunk: "ink/x", rid: anchor.rid ?? "r-ch01", anchor: anchor))])
        return sid
    }

    /// 版を作って採用する。
    @discardableResult
    func adopt(_ eid: String, in rid: String = "r-ch01", unused: [UUID] = [], _ blocks: [JSONValue]) -> String {
        clock.advance(second)
        let previous = state.currentEdition(of: rid)
        prints[rid] = PrintIndex(printJSON(eid, in: rid, unused: unused, blocks))
        metas[eid] = EditionMeta(
            eid: eid, rid: rid, sheetID: sheetID, createdAt: Timestamp.utcMilliseconds(clock.ms), lap: 1, lapKind: "pass", parent: previous, reason: .typeset)
        return write([.edAdopt(rid: rid, eid: eid, prev: previous)])
    }
    func strip(_ rid: String = "r-ch01") -> [UUID] { (model.strips()[rid] ?? []).map(\.oid) }
}

extension Anchor {
    var rid: String? {
        switch target {
        case .region(let rid, _, _, _, _), .block(let rid, _, _, _, _, _), .text(let rid, _, _, _, _, _, _): return rid
        default: return nil
        }
    }
}
