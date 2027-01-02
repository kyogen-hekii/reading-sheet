import Foundation
import RKTypeset
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// 開いているシート（または PDF 文書）1 つ。セッションの変化を受けて、画面に出す形に組み直す。
///
/// UIKit を使わないので、画面の動きのうち「何が、どの op になって、どう見えるか」はここまでで試験できる。
@MainActor public final class SheetDocument {
    public enum Kind: Equatable, Sendable {
        case sheet
        /// PDF 文書。値は、絵の置き場に登録した PDF の名前
        case pages(source: String)
    }

    public let session: any SheetSession
    public let kind: Kind
    public private(set) var composed = ComposedSheet()
    public private(set) var resources = ComposerResources()
    public var composer: SheetComposer { didSet { refresh(nil) } }
    /// 組み直した。値は組み直したリージョン（nil は全部）
    public var onChange: @MainActor (Set<String>?) -> Void = { _ in }
    /// 絵の大きさ（画素）を調べる。ファイルを読むので裏で呼ぶ
    private let measure: @Sendable (URL) -> (width: Double, height: Double)?
    /// まだ op にしていない、流れ込んでいる途中の答え
    private var drafts: [UUID: String] = [:]
    private var lastDerived: [OpBody] = []
    private var loading: Set<String> = []

    public init(session: any SheetSession, kind: Kind = .sheet, composer: SheetComposer = SheetComposer(), measure: @escaping @Sendable (URL) -> (width: Double, height: Double)? = { _ in nil }) {
        self.session = session; self.kind = kind; self.composer = composer; self.measure = measure
        for s in session.state.strokes { if let r = session.ink(s.sid) { resources.ink[s.sid] = InkFacts(r) } }
        noteAssets()
        refresh(nil)
        session.observe { [weak self] in self?.received($0) }
    }

    /// 版の中身と絵の大きさを読む。読めた分から画面に出る。
    public func load() async {
        await loadEditions(Set(session.state.regions.compactMap(\.currentEdition)))
        await loadSizes()
        // 前の版は、付け替えと履歴で要る。画面が出てから読む。
        await loadEditions(Set(await session.editions().map(\.eid)))
    }

    private func loadEditions(_ eids: Set<String>) async {
        var arrived = false
        for eid in eids.sorted() where resources.docs[eid] == nil {
            guard let edition = await session.edition(eid), let doc = try? PrintDoc(json: edition.print) else { continue }
            resources.docs[eid] = doc; arrived = true
        }
        if arrived { refresh(nil) }
    }
    private func loadSizes() async {
        let urls = session.state.assets.filter { resources.assetSizes[$0.sha256] == nil }.map { ($0.sha256, session.assetURL($0.sha256, ext: $0.ext)) }
        guard !urls.isEmpty else { return }
        let measure = measure
        let sizes = await Task.detached { urls.compactMap { sha, url in measure(url).map { (sha, $0) } } }.value
        guard !sizes.isEmpty else { return }
        for (sha, s) in sizes { resources.assetSizes[sha] = Size(s.width, s.height) }
        refresh(nil)
    }
    private func noteAssets() {
        for a in session.state.assets where a.src?.contains("/fig/") == true {
            guard let src = a.src else { continue }
            resources.figures[src] = a.sha256
            resources.figures[FigureRef.pin(src, sha256: a.sha256)] = a.sha256
        }
    }

    // MARK: 変化

    private func received(_ change: SheetChange) {
        for op in change.ops { if case .inkAdd(let a) = op.body, let r = session.ink(a.sid) { resources.ink[a.sid] = InkFacts(r) } }
        if change.source == .ink { for s in session.state.strokes where resources.ink[s.sid] == nil { resources.ink[s.sid] = session.ink(s.sid).map(InkFacts.init) } }
        let bodies = change.ops.map(\.body)
        let isForeign = change.source == .foreign
        if isForeign || bodies.contains(where: { if case .assetAdd = $0 { true } else { false } }) { noteAssets(); Task { await loadSizes() } }
        let wanted = Set(session.state.regions.compactMap(\.currentEdition)).subtracting(resources.docs.keys).subtracting(loading)
        if !wanted.isEmpty {
            loading.formUnion(wanted)
            Task { await loadEditions(wanted); loading.subtract(wanted) }
        }
        // ページの出し入れは並びの全部に関わる。
        // ほかの端末の変更は、op ではなく結果だけが届くので、並びも変わっているかもしれない。
        let wide = change.source == .undo || isForeign || bodies.contains { switch $0 { case .pageAdd, .pageDel, .pageMove, .regionAdd, .regionSet: true; default: false } }
        refresh(wide ? nil : change.regions)
    }

    private func refresh(_ only: Set<String>?) {
        if let only, only.isEmpty { return }
        var state = session.state
        if !drafts.isEmpty {
            var author = OpAuthor(clock: HLC(device: "draft-00000000", last: state.latestHLC))
            state.merge(drafts.map { author.op(.objSet(oid: $0.key, set: ["props.a.smd": .string($0.value)])) })
        }
        composed = compose(state, only)
        onChange(only)
        settle()
    }
    private func compose(_ state: SheetState, _ only: Set<String>?) -> ComposedSheet {
        switch kind {
        case .sheet: composer.compose(state, resources, only: only, previous: composed)
        case .pages(let source): composer.compose(pages: state, source: source, resources, only: only, previous: composed)
        }
    }
    /// 別の版に付いていたものの、今の版での付き先を書き残す（よその端末の op と、版の採用が行き違ったとき）。
    private func settle() {
        let derived = composed.derived
        guard !derived.isEmpty, drafts.isEmpty, !session.state.isReadOnly, derived != lastDerived else { return }
        lastDerived = derived
        session.append(derived, ink: [], group: .automatic)
    }

    /// 流れ込んでいる答えを、op にする前に見せる。
    public func show(draft text: String?, for card: UUID) {
        drafts[card] = text
        if let rid = session.state.effectiveAnchor(ofObject: card)?.rid { refresh([rid]) }
    }

    // MARK: 場所

    public func region(_ rid: String) -> ComposedRegion? { composed.regions[rid] }
    /// シートの座標から、リージョンとその中の座標へ。
    public func locate(_ p: Point2D) -> (rid: String, point: Point2D)? {
        guard let region = composed.scene.region(atY: p.y), let top = composed.scene.top(of: region.rid) else { return nil }
        return (region.rid, Point2D(p.x, p.y - top))
    }
    /// オブジェクトの、シートの座標での枠。
    public func frame(of oid: UUID) -> Rect2D? {
        for region in composed.scene.regions { if let o = region.object(oid), let top = composed.scene.top(of: region.rid) { return o.bounds.offsetBy(Point2D(0, top)) } }
        return nil
    }

    // MARK: 操作（どれも 1 回の undo で戻る）

    /// 選んだものを消す。
    @discardableResult public func delete(_ s: Selection) -> [Op] {
        var bodies: [OpBody] = s.objectIDs.sorted { $0.uuidString < $1.uuidString }.map { .objDel(oid: $0) }
        if !s.strokeIDs.isEmpty { bodies.insert(.inkDel(sids: s.strokeIDs.sorted { $0.uuidString < $1.uuidString }), at: 0) }
        return session.append(bodies)
    }
    @discardableResult public func recolor(_ s: Selection, _ color: [Double]) -> [Op] {
        guard !s.strokeIDs.isEmpty else { return [] }
        return session.append([.inkStyle(sids: s.strokeIDs.sorted { $0.uuidString < $1.uuidString }, color: color, inkType: nil)])
    }
    public func copy(_ s: Selection) -> Clipping? { Clipping(s, in: composed, state: session.state) { session.ink($0) } }
    /// - Parameter corner: シートの座標での左上
    /// - Returns: 貼ったもの（そのまま選んだ状態にする）
    @discardableResult public func paste(_ clip: Clipping, at corner: Point2D) -> Selection {
        guard let (rid, p) = locate(corner), let region = composed.scene.region(rid) else { return Selection() }
        let pasted = clip.paste(at: p, in: region)
        session.append(pasted.bodies, ink: pasted.records, group: .new)
        return pasted.selection
    }
    @discardableResult public func duplicate(_ s: Selection) -> Selection {
        guard let clip = copy(s), let box = bounds(of: s) else { return Selection() }
        return paste(clip, at: box.origin + Point2D(14, 14))
    }
    /// シートの座標での外枠。
    public func bounds(of s: Selection) -> Rect2D? {
        composed.scene.regions.flatMap { region -> [Rect2D] in
            let down = Point2D(0, composed.scene.top(of: region.rid) ?? 0)
            return (composed.regions[region.rid]?.strokes ?? []).filter { s.strokeIDs.contains($0.sid) }.map { $0.bounds.offsetBy(down) }
                + region.objects.filter { s.objectIDs.contains($0.oid) }.map { $0.bounds.offsetBy(down) }
        }.reduce(nil as Rect2D?) { $0?.union($1) ?? $1 }
    }
    /// 手書きを、読み取った文字に置き換える（§5.9 の「手書きのテキスト化」）。1 回の undo で手書きに戻る。
    @discardableResult public func replace(_ strokes: Set<UUID>, with text: String) -> UUID? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, let box = bounds(of: Selection(strokeIDs: strokes)), let (rid, p) = locate(box.origin), let region = composed.scene.region(rid) else { return nil }
        let oid = UUID()
        session.append([.inkDel(sids: strokes.sorted { $0.uuidString < $1.uuidString })] + ObjectFactory.text(Smd.escape(words), at: p, in: region, width: max(120, box.width + 16), oid: oid))
        return oid
    }
    /// 話した言葉を、テキストとして置く。所を見て決めたとは限らないので、書いてあるものに重なるなら、その下へずらす。
    @discardableResult public func write(spoken text: String, at point: Point2D, width: Double) -> UUID? {
        let words = Smd.escape(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !words.isEmpty, let (rid, p) = locate(point), let region = composed.scene.region(rid) else { return nil }
        let height = composer.art.height(ofText: words, width: width)
        let taken = region.objects.map(\.bounds) + region.blocks.flatMap { $0.lines.map(\.frame) + [$0.figure].compactMap { $0 } } + (composed.regions[rid]?.strokes ?? []).map(\.bounds)
        var frame = Rect2D(p.x, p.y, width, height)
        while let hit = taken.filter({ $0.intersects(frame) }).map(\.maxY).max() { frame.y = hit + 8 }
        let oid = UUID()
        session.append(ObjectFactory.text(words, at: frame.origin, in: region, width: width, oid: oid))
        return oid
    }
    /// 重なりのいちばん上・いちばん下へ。
    @discardableResult public func reorder(_ oid: UUID, toFront: Bool) -> [Op] {
        guard let region = composed.scene.regions.first(where: { $0.object(oid) != nil }) else { return [] }
        let others = region.objects.filter { $0.oid != oid }
        return session.append([.objSet(oid: oid, set: ["z": .string(toFront ? ObjectFactory.topZ(others) : ObjectFactory.bottomZ(others))])])
    }
    /// 拾う。帯の終わりに足す。
    /// - Returns: 作ったオブジェクト。同じものをもう拾ってあれば、それ
    @discardableResult public func pick(_ draft: PickDraft) -> UUID {
        let picks = session.state.objects.filter { $0.objectKind == .pick && session.state.effectiveAnchor(ofObject: $0.oid)?.rid == draft.rid }
        if let same = picks.first(where: {
            $0.text("pk") == draft.kind.rawValue && $0.text("src") == draft.source && $0.text("text") == draft.text && $0.prop("fsha")?.stringValue == draft.figureSHA256
        }) { return same.oid }
        let oid = UUID()
        session.append(ObjectFactory.pick(draft, order: picks.count, oid: oid))
        return oid
    }
    /// 絵のアセットを保存して、置く。
    public func insert(_ data: Data, info: (String) -> AssetInfo?, ext: String, at point: Point2D, origin: String) async throws -> UUID? {
        let sha = try await session.writeAsset(data, ext: ext)
        guard let asset = info(sha), let (rid, p) = locate(point), let region = composed.scene.region(rid) else { return nil }
        resources.assetSizes[sha] = Size(asset.pixelWidth, asset.pixelHeight)
        let oid = UUID()
        session.append([asset.op] + ObjectFactory.image(asset, at: p, in: region, origin: origin, oid: oid))
        return oid
    }
    @discardableResult public func setText(_ oid: UUID, _ smd: String) -> [Op] {
        guard let object = session.state.object(oid), object.text("smd") != smd else { return [] }
        // 空にして閉じたら、消したものとして扱う。
        if smd.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return session.append([.objDel(oid: oid)]) }
        return session.append([.objSet(oid: oid, set: ["props.smd": .string(smd)])])
    }

    /// オブジェクトの項目を変える（固定、めくる、残す・消す）。
    @discardableResult public func set(_ oid: UUID, _ props: JSONObject) -> [Op] {
        guard session.state.isObjectAlive(oid) else { return [] }
        return session.append([.objSet(oid: oid, set: props)])
    }

    // MARK: 版

    /// 採用したときの見え方。op はまだ書かない。
    public func preview(_ edition: Edition) throws -> EditionAdoption {
        let doc = try PrintDoc(json: edition.print)
        return try EditionAdoption.plan(rid: edition.meta.rid, doc: doc, state: session.state, resources: resources, composer: composer, extra: AkapenMarks.done(edition.meta, session.state))
    }
    /// 採用と復元。手書きを付け替えて、全部を 1 つの undo グループに入れる。
    @discardableResult public func adopt(_ edition: Edition) throws -> [Op] {
        let plan = try preview(edition)
        resources.docs[edition.meta.eid] = try PrintDoc(json: edition.print)
        return session.append(plan.bodies)
    }
}
