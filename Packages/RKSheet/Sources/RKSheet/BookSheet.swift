import Foundation
import RSFormat
import RSStore

/// 聞きながら拾ったもの（§5.5）。RKListen が作る。
public struct PickDraft: Equatable, Sendable {
    public enum Kind: String, Sendable { case term, passage, figure }
    public var kind: Kind
    /// 本の出典（`kocr://…`）
    public var source: SourceRef
    /// 用語か文。図ではキャプション
    public var text: String
    /// 図の ID
    public var figure: String?
    public init(_ kind: Kind, source: SourceRef, text: String, figure: String? = nil) {
        self.kind = kind; self.source = source; self.text = text; self.figure = figure
    }
}

/// 開いている本のシート。`SheetSession` に、読書ノートとしての構造（リージョン・周回・拾い帯・差し込み位置）を足す。
///
/// 状態は持たず、いつもセッションから作り直す。覚えておくのは、不変の版の索引だけ。
public final class BookSheet: Sendable {
    public struct LoadedEdition: Sendable {
        public var meta: EditionMeta
        public var print: PrintIndex
    }
    public let session: SheetSession
    private let editions = Locked<[String: LoadedEdition]>([:])
    let cards = Locked<BookCard?>(nil)

    public init(_ session: SheetSession) { self.session = session }

    public var sheetID: UUID { session.ref.sheetID }
    public var bookID: String { session.ref.bookID }

    /// 版は不変なので、1 度読めば覚えておける。まだ届いていなければ nil（次に尋ねたときに探し直す）。
    public func edition(_ eid: String) -> LoadedEdition? {
        if let known = editions.value[eid] { return known }
        guard let edition = try? session.edition(eid) else { return nil }
        let loaded = LoadedEdition(meta: edition.meta, print: PrintIndex(edition.print))
        editions.update { $0[eid] = loaded }
        return loaded
    }

    /// 今のシート。初めての版はファイルから読むので、画面の外で呼ぶ。
    public func model() -> SheetModel {
        let state = session.state
        var prints: [String: PrintIndex] = [:]
        for region in state.regions { if let eid = region.currentEdition { prints[region.rid] = edition(eid)?.print } }
        return SheetModel(sheetID: sheetID, state: state, prints: prints)
    }

    public func facts(_ model: SheetModel? = nil) -> SheetFacts { (model ?? self.model()).facts { self.edition($0)?.meta } }

    // MARK: 書く

    /// 本に合わせて、足りないリージョンを足す。何度呼んでもよい。
    /// - Returns: 足した数
    @discardableResult
    public func prepareRegions(_ outline: BookOutline) throws -> Int {
        let ops = session.withState { SheetStructure.missingRegions(outline, in: $0) }
        guard !ops.isEmpty else { return 0 }
        // ユーザーの行為ではないので、undo で消えないようにする。
        try session.perform(ops, .automatic)
        return ops.count
    }

    /// 周回を始める（§3.4）。始めた op 自身にも、新しい周回の番号が付く。
    /// - Parameter kind: 省けば、1 周目は通し、2 周目は詰め、3 周目からは再収穫
    @discardableResult
    public func startLap(_ number: Int, kind: SheetStructure.LapKind? = nil) throws -> [Op] {
        let op = try SheetStructure.startLap(number, kind: kind, in: session.state)
        return try session.perform([op], lap: number)
    }

    /// 拾い帯に置く。ファイルを待たないので、再生を止めずに呼べる（P11 の 150ms）。
    @discardableResult
    public func pick(_ draft: PickDraft, in rid: String) throws -> UUID {
        let oid = UUID()
        var props: JSONObject = ["pk": .string(draft.kind.rawValue), "src": .string(draft.source.description), "text": .string(draft.text), "state": "new"]
        props.put("fig", draft.figure.map(JSONValue.string))
        // `withState` に型付き throws のクロージャを渡すと、Swift 6.4.4 のコンパイラが落ちる。投げずに nil で返す。
        guard let z = session.withState({ $0.region(rid) == nil ? nil : $0.frontZ }) else { throw SheetError.unknownRegion(rid) }
        let anchor = Anchor(.region(rid: rid, band: .picks, x: 0, y: 0, eid: nil))
        try session.perform([.objAdd(ObjectAdd(oid: oid, kind: "pick", rid: rid, anchor: anchor, size: [0, 0], z: z, props: props))])
        return oid
    }

    /// 問答カードを置く所（§5.6）。
    public func placement(for targets: [SourceRef], in rid: String) -> CardPlacement {
        let model = model()
        return model.placement(at: model.insertPosition(for: targets, in: rid), geometry: session.manifest.geometry)
    }

    /// 会話の結論を置く所（§15.3.3）。
    public func conclusionPlacement(target: SourceRef?, confidence: Double, thread: String, in rid: String) -> CardPlacement {
        let model = model()
        return model.placement(
            at: model.conclusionPosition(target: target, confidence: confidence, thread: thread, in: rid), geometry: session.manifest.geometry)
    }
}

extension SheetState {
    /// いちばん手前の重なり順。
    var frontZ: String {
        let top = objects.map(\.z).filter(FractionalIndex.isValid).max { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        return FractionalIndex.between(top, nil) ?? "a0"
    }
}

/// ロック付きの値。
final class Locked<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value { lock.withLock { stored } }
    func update<T>(_ body: (inout Value) -> T) -> T { lock.withLock { body(&stored) } }
}
