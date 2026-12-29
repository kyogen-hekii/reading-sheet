import Foundation
import RSFormat
import RSStore

/// 問いの対象（§5.6）。
public struct ContextTarget: Equatable, Sendable {
    /// 録音中のタップや囲みの印（①②）。`u`・`v` は図の中の割合
    public struct Mark: Equatable, Sendable {
        public var number: Int
        public var u: Double
        public var v: Double
        public init(_ number: Int, u: Double, v: Double) { self.number = number; self.u = u; self.v = v }
    }
    public var ref: SourceRef
    public var marks: [Mark]
    public init(_ ref: SourceRef, marks: [Mark] = []) { self.ref = ref; self.marks = marks }
}

/// 文脈の層（§6.4）。
public enum ContextTier: String, CaseIterable, Sendable {
    /// 対象、近傍、章、本のカード、本文の全量
    case target = "T0", near = "T1", chapter = "T2", card = "T3", book = "T4"

    /// 周回ごとの既定。1 周目は軽くし、図について聞かれたときと 2 周目からは章の本文を入れる。
    public static func plan(lap: Int, hasFigure: Bool, wholeBook: Bool) -> [ContextTier] {
        if wholeBook { return [.target, .near, .card, .book] }
        return lap >= 2 || hasFigure ? [.target, .near, .chapter, .card] : [.target, .near, .card]
    }
}

/// 組み立てた文脈。RSLLM の `AskContext` と同じ分け方にしてある（変わりにくい順に、カード → 章パック → 対象と近傍）。
public struct SheetContext: Equatable, Sendable {
    /// 本のカード（T3）
    public var card: String
    /// 章パック（T2）か、本文の全量（T4）
    public var pack: String?
    /// 対象と近傍（T0・T1）。§6.3 の文脈 JSON
    public var detail: JSONValue
    /// 対象の図と画像。縮めて送るのは RSLLM の側
    public var images: [URL]
    /// 交換ログに残す、入れた範囲
    public var scope: [String]
    public var tiers: [ContextTier]
}

public enum ContextToolError: Error, Equatable, Sendable {
    case unknownTool(String)
    case badInput(String)
    case notFound(String)
}

/// 覚えてある本のカード。
struct BookCard: Sendable {
    var text: String
    var lap: Int
    var editions: [String]
    var usedAt: Int64
}

/// 問いの文脈（T0〜T4）を組み立て、本を引くツールに答える（§6.3・§6.4）。継ぎ目 `ContextProvider` の中身。
///
/// プロトコル自身は RSLLM が持つ。RKSheet は RSLLM を import しないので、アプリで薄く包む（NOTES）。
/// 問い 1 つごとに作る。
public struct AskContextBuilder: Sendable {
    public let sheet: BookSheet
    public let book: any BookSource
    /// 今いるリージョン
    public let region: String
    /// 近くの手書きの文字起こし（RSSearch の索引）
    private let handwriting: @Sendable (Set<UUID>) -> [String]
    private let now: @Sendable () -> Int64

    static let neighborCount = 3, qaCount = 5
    /// 設計に無い上限（レーン E）。拾いの多い章でも、近傍を 3k トークンに収めるため。
    static let pickLimit = 20, handwritingLimit = 10
    /// カードを作り直さずに使う時間。キャッシュの寿命（1 時間）に合わせる。
    static let cardLifetime: Int64 = 3_600_000

    public init(
        sheet: BookSheet, book: any BookSource, region: String, handwriting: @escaping @Sendable (Set<UUID>) -> [String] = { _ in [] },
        now: @escaping @Sendable () -> Int64 = HLC.systemNow
    ) {
        self.sheet = sheet; self.book = book; self.region = region; self.handwriting = handwriting; self.now = now
    }

    public func context(for targets: [ContextTarget], wholeBook: Bool = false) -> SheetContext {
        let model = sheet.model(), state = model.state
        let lap = state.currentLap?.number ?? 1, kind = state.currentLap?.kind ?? SheetStructure.LapKind.standard(1).rawValue
        let resolved = targets.map { resolve($0, model) }
        let tiers = ContextTier.plan(lap: lap, hasFigure: resolved.contains { $0.isFigure }, wholeBook: wholeBook)
        let chapter = state.region(region)?.chapterID

        var scope: [String] = [], pack: String?
        if tiers.contains(.book) {
            pack = book.outline.chapters.map(chapterPack).joined(separator: "\n\n")
            scope = book.outline.chapters.map { SourceRef.chapter(book: book.outline.bookID, id: $0.id).description }
        } else if tiers.contains(.chapter), let found = book.outline.chapters.first(where: { $0.id == chapter }) {
            pack = chapterPack(found)
            scope = [SourceRef.chapter(book: book.outline.bookID, id: found.id).description]
        }

        let detail: JSONValue = [
            "lap": JSONValue(lap), "lap_kind": .string(kind), "rid": .string(region), "targets": .array(resolved.map(\.json)),
            "near": .array(near(resolved, model).map { ["uri": .string($0.ref.description), "text": .string($0.text)] }),
            "recent_qa": .array(recentQuestions(model)), "picks": .array(recentPicks(model)),
            "handwriting_near": JSONValue(strings: nearHandwriting(resolved, model)),
        ]
        var images: [URL] = []
        for url in resolved.compactMap(\.image) where !images.contains(url) { images.append(url) }
        return SheetContext(card: card(model, lap: lap, kind: kind), pack: pack, detail: detail, images: images, scope: scope, tiers: tiers)
    }

    // MARK: T0 対象

    private struct Resolved {
        var ref: SourceRef
        var json: JSONValue
        /// 前後を引くための、本か印刷のブロック
        var places: [SourceRef]
        var image: URL?
        var isFigure = false
    }

    private func resolve(_ target: ContextTarget, _ model: SheetModel) -> Resolved {
        var json: JSONObject = [:], out = Resolved(ref: target.ref, json: .null, places: [])
        func figure(_ found: BookFigure) {
            json["kind"] = "figure"
            json["uri"] = .string(found.ref.description)
            json["caption"] = .string(found.caption)
            json["internal_text"] = .string(found.internalText)
            out.image = found.image
            out.isFigure = true
            out.places = [found.place].compactMap { $0 }
        }
        switch target.ref {
        case .figure:
            if let found = book.figure(target.ref) { figure(found) } else { json = ["kind": "figure", "uri": .string(target.ref.description)] }
        case .block:
            json = ["kind": "block", "uri": .string(target.ref.description), "text": .string(book.passage(target.ref)?.text ?? "")]
            out.places = [target.ref]
        case .printed(_, let rid, let bid, let eid):
            json = ["kind": "block", "uri": .string(target.ref.description)]
            // 前の版のブロックを指していても、その版の文字を渡す（版は消えない）。
            if let print = (eid ?? model.state.currentEdition(of: rid)).flatMap({ sheet.edition($0)?.print }), let block = print.block(bid) {
                json["text"] = .string(block.bid == block.root ? print.text(ofRoot: bid) : block.text)
                json["src"] = JSONValue(strings: block.sources.map(\.description))
                if let ref = block.figure {
                    let source: SourceRef? = if case .object(let oid) = ref { model.state.object(oid)?.source } else { ref }
                    if let found = source.flatMap({ book.figure($0) }) { figure(found) }
                }
            }
            out.places.append(target.ref)
        case .object(let oid):
            guard let object = model.state.object(oid) else { break }
            if let source = object.source, let found = book.figure(source) {
                figure(found)
            } else {
                json["kind"] = .string(object.kind)
                json["uri"] = .string("rs://sheet/\(model.sheetID.rsString)/o/\(oid.rsString)")
                let text = object.kind == "qa" ? object.talk : object.text
                if !text.isEmpty { json["text"] = .string(text) }
                if let source = object.source {
                    json["src"] = .string(source.description)
                    out.places.append(source)
                }
            }
            // 貼った写真が、本のどこか分かっているとき（§4.7 の `origin.resolved`）。
            if let known = object.props["origin"]?["resolved"]?.stringValue.map({ SourceRef($0) }) {
                if case .figure = known { out.places += [book.figure(known)?.place].compactMap { $0 } } else { out.places.append(known) }
            }
            if let hash = object.props["asset"]?.stringValue {
                let ext = model.state.assets.first { $0.sha256 == hash }?.ext
                if out.image == nil, object.kind != "audio", let ext { out.image = sheet.session.assetURL(hash, ext: ext) }
            }
            if case .use(let anchor, let rid)? = model.state.effectiveAnchor(ofObject: oid) {
                switch anchor.target {
                case .block(_, let eid, let bid, _, _, _), .text(_, let eid, let bid, _, _, _, _):
                    out.places.append(.printed(sheet: model.sheetID, rid: rid, bid: bid, eid: eid))
                default: break
                }
            }
        case .chapter, .other:
            json = ["kind": "other", "uri": .string(target.ref.description)]
        }
        if !target.marks.isEmpty {
            json["marks"] = .array(target.marks.map { ["n": JSONValue($0.number), "u": .double($0.u), "v": .double($0.v)] })
        }
        out.json = .object(json)
        return out
    }

    // MARK: T1 近傍

    private func near(_ targets: [Resolved], _ model: SheetModel) -> [BookPassage] {
        var seen = Set(targets.map(\.ref)), out: [BookPassage] = []
        func add(_ passage: BookPassage) {
            if !passage.text.isEmpty, seen.insert(passage.ref).inserted { out.append(passage) }
        }
        for place in targets.flatMap(\.places) {
            if case .printed(let id, let rid, let bid, let eid) = place {
                guard let print = (eid ?? model.state.currentEdition(of: rid)).flatMap({ sheet.edition($0)?.print }) else { continue }
                let (before, after) = print.neighbors(of: bid, count: Self.neighborCount)
                for root in before + after { add(BookPassage(.printed(sheet: id, rid: rid, bid: root, eid: print.eid), print.text(ofRoot: root))) }
            } else {
                let (before, after) = book.neighbors(of: place, count: Self.neighborCount)
                for passage in before { add(passage) }
                // 図の出てくる所のブロックは、対象そのものではないので入れる。
                if let here = book.passage(place) { add(here) }
                for passage in after { add(passage) }
            }
        }
        return out
    }

    private func recentQuestions(_ model: SheetModel) -> [JSONValue] {
        let cards = model.state.objects.filter { $0.kind == "qa" && model.state.effectiveAnchor(ofObject: $0.oid)?.rid == region }
        return cards.flatMap(\.turns).filter { $0.state == "done" }.suffix(Self.qaCount).map { turn in
            ["q": .string(turn.question), "a_head": .string(String(turn.answer.split(separator: "\n").first ?? ""))]
        }
    }

    private func recentPicks(_ model: SheetModel) -> [JSONValue] {
        let picks = model.state.objects.filter { $0.kind == "pick" && model.state.effectiveAnchor(ofObject: $0.oid)?.rid == region }
        return picks.suffix(Self.pickLimit).map { pick in
            ["pk": pick.props["pk"] ?? .null, "text": .string(pick.text), "lap": pick.lap.map { JSONValue($0) } ?? .null]
        }
    }

    /// 対象のブロックか、対象のオブジェクトに付いた手書き。
    private func nearHandwriting(_ targets: [Resolved], _ model: SheetModel) -> [String] {
        var blocks: Set<String> = [], objects: Set<UUID> = []
        for target in targets {
            for ref in [target.ref] + target.places {
                switch ref {
                case .printed(_, _, let bid, _): blocks.insert(bid)
                case .object(let oid): objects.insert(oid)
                default: if let block = model.prints[region]?.block(showing: ref, objects: { model.state.object($0)?.source }) { blocks.insert(block.bid) }
                }
            }
        }
        guard !blocks.isEmpty || !objects.isEmpty else { return [] }
        let near = model.state.strokes.filter { stroke in
            guard case .use(let anchor, region)? = model.state.effectiveAnchor(ofStroke: stroke.sid) else { return false }
            switch anchor.target {
            case .block(_, _, let bid, _, _, _), .text(_, _, let bid, _, _, _, _): return blocks.contains(bid)
            case .object(let oid, _, _, _): return objects.contains(oid)
            default: return false
            }
        }
        return near.isEmpty ? [] : Array(handwriting(Set(near.map(\.sid))).prefix(Self.handwritingLimit))
    }

    // MARK: T2・T4 本文

    /// 章の本文（`seq-idx` 付き）と図の一覧。同じ章なら、いつもバイト単位で同じになる（キャッシュが効く）。
    private func chapterPack(_ chapter: BookOutline.Chapter) -> String {
        var lines = ["# \(chapter.title)（\(chapter.id)）"]
        // 図だけのブロックには文が無い。図は下の一覧に出す。
        for passage in book.passages(inChapter: chapter.id) where !passage.text.isEmpty {
            if case .block(_, let key) = passage.ref { lines.append("[\(key)] \(passage.text)") }
        }
        let figures = book.figures(inChapter: chapter.id)
        if !figures.isEmpty { lines += ["", "## 図"] }
        for figure in figures {
            guard case .figure(_, let id) = figure.ref else { continue }
            var line = "- \(id)"
            if case .block(_, let key)? = figure.place { line += "（\(key) の後）" }
            line += " " + (figure.caption.isEmpty ? "キャプションなし" : figure.caption)
            if !figure.internalText.isEmpty { line += "｜図の中の文字: " + figure.internalText }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }

    // MARK: T3 本のカード

    /// 書名・目次・版の見出し・拾った用語・周回。
    ///
    /// 章パックの前に置くので、1 文字でも変わると章パックのキャッシュまで無駄になる。拾うたびには作り直さず、
    /// 周回か版が変わったときと、1 時間使わなかったときだけ作り直す（その間の拾いは、近傍の `picks` に入る）。
    private func card(_ model: SheetModel, lap: Int, kind: String) -> String {
        let time = now(), editions = model.state.regions.compactMap(\.currentEdition)
        return sheet.cards.update { known in
            if known == nil || known!.lap != lap || known!.editions != editions || time - known!.usedAt >= Self.cardLifetime {
                known = BookCard(text: makeCard(model, lap: lap, kind: kind), lap: lap, editions: editions, usedAt: time)
            }
            known!.usedAt = time
            return known!.text
        }
    }

    private func makeCard(_ model: SheetModel, lap: Int, kind: String) -> String {
        var lines = ["書名: \(book.outline.title)", "今の周回: \(lap)（\(kind)）", "目次:"]
        for chapter in book.outline.chapters {
            var line = "- \(chapter.id) \(chapter.title)"
            // 版の要約は形式に無いので、節の見出しを並べて代わりにする。
            if let headings = model.prints[RSID.region(chapterID: chapter.id)]?.headings, !headings.isEmpty {
                line += " — " + String(headings.joined(separator: "／").prefix(80))
            }
            lines.append(line)
        }
        var terms: [String] = []
        for pick in model.state.objects where pick.kind == "pick" && pick.props["pk"] == "term" && !terms.contains(pick.text) { terms.append(pick.text) }
        if !terms.isEmpty { lines.append("拾った用語: " + terms.joined(separator: "、")) }
        return lines.joined(separator: "\n")
    }

    // MARK: ツール（§6.3）

    public struct ToolOutput: Equatable, Sendable {
        public var json: JSONValue
        public var image: URL?
    }

    /// `search_book`・`get_blocks`・`get_figure`。端末の中だけで答える。
    public func runTool(_ name: String, _ input: JSONValue) throws -> ToolOutput {
        func json(_ passages: [BookPassage]) -> JSONValue {
            .array(passages.map { ["uri": .string($0.ref.description), "text": .string($0.text)] })
        }
        switch name {
        case "search_book":
            guard let query = input["query"]?.stringValue, !query.isEmpty else { throw ContextToolError.badInput("query が無い") }
            let chapter = input["scope"] == "chapter" ? sheet.session.withState { $0.region(region)?.chapterID } : nil
            return ToolOutput(json: json(try book.search(query, chapter: chapter, limit: 8)))
        case "get_blocks":
            guard let uris = input["uris"]?.arrayValue?.compactMap(\.stringValue), !uris.isEmpty else { throw ContextToolError.badInput("uris が無い") }
            let found = uris.compactMap { book.passage(SourceRef($0)) }
            guard !found.isEmpty else { throw ContextToolError.notFound(uris.joined(separator: "、")) }
            return ToolOutput(json: json(found))
        case "get_figure":
            guard let id = input["fig_id"]?.stringValue else { throw ContextToolError.badInput("fig_id が無い") }
            guard let figure = book.figure(.figure(book: book.outline.bookID, id: id)) else { throw ContextToolError.notFound(id) }
            return ToolOutput(
                json: ["uri": .string(figure.ref.description), "caption": .string(figure.caption), "internal_text": .string(figure.internalText)],
                image: figure.image)
        default: throw ContextToolError.unknownTool(name)
        }
    }

    // MARK: 結論の落とし先の候補（§15.3.3 の 1）

    public struct Candidate: Equatable, Sendable {
        public var ref: SourceRef
        /// `block`（印刷）/ `book`（本文）/ `figure` / `pick` など
        public var kind: String
        public var text: String
        /// 属するリージョン。結論を置くときに `ConclusionDraft.rid` に入れる
        public var rid: String?
    }

    /// スレッドの対象 → その前後 → 問答に出てきた拾った用語の初出 → 検索の上位、の順に、最大 12 件。
    public func conclusionCandidates(thread: String) -> [Candidate] {
        let model = sheet.model()
        let cards = model.state.objects.filter { $0.kind == "qa" && $0.props["thread"]?.stringValue == thread }
        guard !cards.isEmpty else { return [] }
        var out: [Candidate] = [], seen: Set<SourceRef> = []
        func add(_ ref: SourceRef, _ kind: String, _ text: String) {
            guard !text.isEmpty, out.count < 12, seen.insert(ref).inserted else { return }
            let rid: String? =
                switch ref {
                case .printed(_, let rid, _, _): rid
                case .object(let oid): model.state.effectiveAnchor(ofObject: oid)?.rid
                default: book.chapterID(of: ref).map { RSID.region(chapterID: $0) }
                }
            out.append(Candidate(ref: ref, kind: kind, text: text, rid: rid))
        }
        let targets = cards.flatMap(\.targets).map { resolve(ContextTarget($0), model) }
        for target in targets {
            let text = (target.json["text"] ?? target.json["caption"])?.stringValue ?? ""
            add(target.ref, target.json["kind"]?.stringValue ?? "", text)
        }
        for passage in near(targets, model) {
            if case .printed = passage.ref { add(passage.ref, "block", passage.text) } else { add(passage.ref, "book", passage.text) }
        }
        let talk = cards.map(\.talk).joined(separator: "\n")
        for pick in model.state.objects where pick.kind == "pick" && pick.props["pk"] == "term" && !pick.text.isEmpty && talk.contains(pick.text) {
            for region in model.state.regions {
                guard let print = model.prints[region.rid], let block = print.blocks.first(where: { $0.text.contains(pick.text) }) else { continue }
                add(.printed(sheet: model.sheetID, rid: region.rid, bid: block.bid, eid: print.eid), "block", block.text)
                break
            }
            add(.object(pick.oid), "pick", pick.text)
        }
        for passage in (try? book.search(cards.last!.turns.last?.question ?? "", chapter: nil, limit: 8)) ?? [] { add(passage.ref, "book", passage.text) }
        return out
    }
}

extension SheetObject {
    /// 拾い・テキスト・結論の文字
    var text: String { props["text"]?.stringValue ?? props["smd"]?.stringValue ?? props["caption"]?.stringValue ?? "" }

    struct Turn: Equatable, Sendable {
        var question: String
        var answer: String
        /// `queued` / `streaming` / `done` / `error` / `stale`
        var state: String
        var isWaiting: Bool { state == "queued" || state == "streaming" }
    }
    /// 問答の往復（古い順）。続けて問うた分は `props.turns.<番号>` にある（番号は 2 から。RSLLM の `AskCard` と同じ）。
    var turns: [Turn] {
        let rest = (props["turns"]?.objectValue?.members ?? []).compactMap { m in Int(m.key).map { ($0, m.value) } }.sorted { $0.0 < $1.0 }
        return ([.object(props)] + rest.map(\.1)).map { turn in
            Turn(
                question: turn["q"]?["text"]?.stringValue ?? "", answer: turn["a"]?["smd"]?.stringValue ?? "",
                state: turn["a"]?["state"]?.stringValue ?? "")
        }
    }
    /// 問いと答えを続けたもの
    var talk: String { turns.flatMap { [$0.question, $0.answer] }.filter { !$0.isEmpty }.joined(separator: "\n") }
}
