import Foundation
import RKBible
import RKTypeset
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// 投げ縄で囲んだ、印刷層のブロック（§7.5 の手順 1）。
public struct CircledBlocks: Equatable, Sendable {
    public var rid: String
    public var eid: String
    public var bids: [String]
    /// リージョンの座標での外枠
    public var frame: Rect2D
}

extension SheetDocument {
    /// 枠の 70% 以上が囲みに入ったブロック。いちばん多く入ったリージョンのものだけにする。
    /// - Parameter polygon: シートの座標
    public func blocks(circledBy polygon: [Point2D], threshold: Double = 0.7) -> CircledBlocks? {
        guard polygon.count > 2, let box = Rect2D(enclosing: polygon) else { return nil }
        var best: CircledBlocks?
        for region in composed.scene.regions {
            guard let eid = region.eid, let top = composed.scene.top(of: region.rid), top <= box.maxY, top + region.height >= box.y else { continue }
            let local = polygon.map { Point2D($0.x, $0.y - top) }
            let inside = region.blocks.filter { Self.share(of: $0.frame, in: local) >= threshold }
            let frame = inside.map(\.frame).reduce(nil as Rect2D?) { $0?.union($1) ?? $1 }
            if let frame, inside.count > best?.bids.count ?? 0 { best = CircledBlocks(rid: region.rid, eid: eid, bids: inside.map(\.bid), frame: frame) }
        }
        return best
    }
    /// 囲んだ範囲そのもの（PDF のページ。ブロックが無いので、枠だけを使う）。
    public func area(circledBy polygon: [Point2D]) -> CircledBlocks? {
        guard polygon.count > 2, let box = Rect2D(enclosing: polygon), box.width > 8, box.height > 8, let (rid, _) = locate(box.center),
              let region = composed.regions[rid]?.scene, let top = composed.scene.top(of: rid),
              let inside = box.offsetBy(Point2D(0, -top)).intersection(Rect2D(0, 0, region.width, region.height)) else { return nil }
        return CircledBlocks(rid: rid, eid: "", bids: [], frame: inside)
    }
    /// 枠の面積のうち、囲みに入っている割合（9×9 の格子で数える）。
    private static func share(of r: Rect2D, in polygon: [Point2D]) -> Double {
        let n = 9
        var hits = 0
        for i in 0..<n { for j in 0..<n where Lasso.contains(polygon, Point2D(r.x + r.width * (Double(i) + 0.5) / Double(n), r.y + r.height * (Double(j) + 0.5) / Double(n))) { hits += 1 } }
        return Double(hits) / Double(n * n)
    }
    /// リージョンの全部、またはシートのブロックの全部（「このリージョンを型にする」）。
    public func allBlocks(of rid: String) -> CircledBlocks? {
        guard let region = composed.regions[rid]?.scene, let eid = region.eid, !region.blocks.isEmpty else { return nil }
        return CircledBlocks(rid: rid, eid: eid, bids: region.blocks.map(\.bid), frame: Rect2D(0, 0, region.width, region.height))
    }
    /// 囲んだ部分に掛かる節（「型を当てる」の範囲）。
    public func sections(of blocks: CircledBlocks) -> [String] {
        resources.docs[blocks.eid]?.sections.filter { s in s.blocks.contains { blocks.bids.contains($0.meta.bid) } }.map(\.sid) ?? []
    }

    /// 型にする（§7.5）。LLM を使わずに作れる分で、すぐに保存できる。
    /// - Returns: 型と、シートに書く op
    public func nominate(_ blocks: CircledBlocks, with selection: RSCanvasCore.Selection, name: String?, goodPoint: String?, device: String, id: String = RSID.dated("pt"), now: Date = Date()) throws -> (entry: PatternCollection.Entry, op: OpBody) {
        guard let doc = resources.docs[blocks.eid] else { throw PatternShelf.Failure.noPrint }
        let state = session.state, region = state.region(blocks.rid), lap = state.currentLap
        let sids = selection.strokeIDs.sorted { $0.uuidString < $1.uuidString }, oids = selection.objectIDs.sorted { $0.uuidString < $1.uuidString }
        let f = blocks.frame
        let made = try RKBible.nominate(
            .init(doc: doc, bids: blocks.bids, sids: sids.map(\.rsString), oids: oids.map(\.rsString), bbox: Rect(f.x, f.y, f.width, f.height)),
            .init(patternID: id, bookID: session.manifest.bookID, bookTitle: session.manifest.title, chapterTitle: region?.title ?? blocks.rid, sheetID: session.manifest.sheetID.rsString,
                  lap: lap?.number ?? 1, lapKind: lap?.kind ?? "pass", at: Timestamp.local(now), device: device, name: name.flatMap { $0.isEmpty ? nil : $0 }, goodPoint: goodPoint.flatMap { $0.isEmpty ? nil : $0 }))
        let op = OpBody.patNominate(PatternNomination(patternID: id, rev: 1, rid: blocks.rid, eid: blocks.eid, bids: made.op.bids, sids: sids, oids: oids, bbox: [f.x, f.y, f.width, f.height]))
        return (made.entry, op)
    }
}

/// 型の置き場所（`_system/bible/patterns/`。§7.0）。組み込みの初期在庫は、登録するまで候補として並べる。
///
/// 書き込みは本来 RSStore（レーン E）の仕事。それができるまでの間、同じ形のファイルをここで書く。
public struct PatternShelf: Sendable {
    public enum Failure: Error, Equatable { case noPrint, notEditable }
    public typealias Entry = PatternCollection.Entry
    public let folder: URL
    /// - Parameter system: `_system/` のフォルダ
    public init(system: URL) { folder = system.appending(path: "bible/patterns", directoryHint: .isDirectory) }

    /// 使える型を先に、初期在庫の候補を後に。読めないものは飛ばして、理由を返す。
    public func load() -> (entries: [Entry], problems: [String]) {
        var entries: [Entry] = [], problems: [String] = []
        if FileManager.default.fileExists(atPath: folder.path) {
            do { let (own, issues) = try PatternCollection.load(folder); entries = own.entries; problems += issues.map(\.message) } catch { problems.append("\(error)") }
        }
        if let (stock, _) = try? PatternCollection.initialInventory() {
            let known = Set(entries.compactMap { Self.candidate($0.pattern) }), ids = Set(entries.map(\.pattern.id))
            entries += stock.entries.filter { !ids.contains($0.pattern.id) && !(Self.candidate($0.pattern).map(known.contains) ?? false) }.map(Self.unregistered)
        }
        func rank(_ s: Pattern.Status) -> Int { switch s { case .active: 0; case .paused: 1; case .candidate: 2; default: 3 } }
        return (entries.enumerated().sorted { (rank($0.element.pattern.status), $0.offset) < (rank($1.element.pattern.status), $1.offset) }.map(\.element), problems)
    }
    private static func candidate(_ p: Pattern) -> String? { if case .handout(let h) = p.origin { h.candidateId } else { nil } }
    /// 組み込みの在庫のデータは登録済み（`active`）の形をしているが、ユーザーが登録するまでは型ではない（§7.3）。
    /// この Vault にはまだファイルも無いので、登録の記録を外して候補に戻す。
    private static func unregistered(_ entry: Entry) -> Entry {
        var e = entry
        e.pattern.status = .candidate
        if case .handout(var h) = e.pattern.origin {
            h.registeredAt = nil; h.registeredBy = nil
            e.pattern.origin = .handout(h)
        }
        return e
    }

    /// 出所のバッジ（§7.6）。
    public static func badge(_ p: Pattern) -> String {
        switch p.origin {
        case .handout(let h): "塾 \(h.doc) p.\(h.page)"
        case .sheet(let s): "『\(s.bookTitle)』\(s.lap)周目"
        }
    }

    public func example(of p: Pattern) -> URL? { p.example.map { folder.appending(path: p.id).appending(path: $0) } }

    /// 新しい型、または新しい版。見本の絵は新しい型のときだけ書く。
    public func write(_ entry: Entry, example: Data? = nil) throws {
        let at = folder.appending(path: entry.pattern.id, directoryHint: .isDirectory), revisions = at.appending(path: "revisions", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: revisions, withIntermediateDirectories: true)
        // 版の写しと骨格を先に、`pattern.json` を最後に書く。これがあれば、ほかも揃っている。
        try Revision(entry).encoded().write(to: revisions.appending(path: "\(entry.pattern.rev).json"), options: .atomic)
        try RSJSON.encode(entry.skeleton, pretty: true).write(to: at.appending(path: entry.pattern.skeleton), options: .atomic)
        if let example, let name = entry.pattern.example { try example.write(to: at.appending(path: name), options: .atomic) }
        try PatternJSON.encode(entry.pattern).write(to: at.appending(path: "pattern.json"), options: .atomic)
    }

    /// 名前・説明の編集。版を 1 つ進める。
    @discardableResult public func revise(_ entry: Entry, name: String, description: String, reason: String = "手での編集", now: Date = Date()) throws -> Entry {
        guard entry.pattern.status != .candidate else { throw Failure.notEditable }
        var e = entry
        e.pattern.name = name; e.pattern.description = description; e.pattern.rev += 1
        e.pattern.changelog.append(.init(rev: e.pattern.rev, at: Timestamp.local(now), by: "user", reason: reason))
        try write(e)
        return e
    }
    /// 一時停止・再開・引退・指名の取り消し。中身は変わらないので、版は進めない。
    @discardableResult public func set(_ status: Pattern.Status, _ entry: Entry) throws -> Entry {
        guard entry.pattern.status != .candidate else { throw Failure.notEditable }
        var e = entry
        e.pattern.status = status
        try PatternJSON.encode(e.pattern).write(to: folder.appending(path: e.pattern.id).appending(path: "pattern.json"), options: .atomic)
        return e
    }
    /// シートの指名と、型の状態を合わせる（指名を undo したら `withdrawn`、redo したら戻す。§7.4）。
    public func follow(_ nominations: [RSFormat.Nomination]) throws {
        let own = load().entries
        for n in nominations {
            guard let e = own.first(where: { $0.pattern.id == n.nomination.patternID }) else { continue }
            if n.isWithdrawn, e.pattern.status == .active { try set(.withdrawn, e) }
            if !n.isWithdrawn, e.pattern.status == .withdrawn { try set(.active, e) }
        }
    }
}
