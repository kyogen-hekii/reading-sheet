import Foundation
import RKSheet
import RSAppCore
import RSFlow
import RSFormat
import RSLLM
import RSStore

/// 1 枚のシートで Claude に頼む仕事（問い・清書・赤ペン・結論）。画面には、`Ports.swift` の口として渡す。
///
/// 同じシートを 2 つの窓で開いても 1 つだけにする（本のカードを使い回して、キャッシュを効かせるため）。
public final class SheetAssistant: AskService, @unchecked Sendable {
    let assistant: Assistant
    let base: RSStore.SheetSession
    let sheet: BookSheet
    let lock = NSLock()
    /// 採用か、やめるかを待っている版
    var waiting: [String: WaitingEdition] = [:]
    /// 取り出したばかりの結論（スレッドごと）
    var conclusions: [String: JSONObject] = [:]
    private var emitting: @Sendable (FlowEvent) -> Void = { _ in }

    init(_ assistant: Assistant, _ base: RSStore.SheetSession) { self.assistant = assistant; self.base = base; sheet = BookSheet(base) }

    var bookID: String { sheet.bookID }
    var sheetID: String { sheet.sheetID.rsString }
    func book(_ state: SheetState) -> any RKSheet.BookSource { assistant.books.source(bookID, title: base.manifest.title, state: state) }

    /// 仕事の途中で起きたこと（`proposal.created` など）の知らせ先。
    public func onEvent(_ body: @escaping @Sendable (FlowEvent) -> Void) { lock.withLock { emitting = body } }
    func emit(_ event: FlowEvent) { lock.withLock { emitting }(event) }

    /// - Parameter confirmed: 見込み額を見て、ユーザーが承知したか
    func options(confirmed: Bool, log: (any ExchangeSink)? = nil) -> LLMCallOptions {
        LLMCallOptions(scope: BudgetScope(bookID: bookID, confirmed: confirmed ? Set(BudgetLimit.allCases) : []), log: log ?? assistant.log(base))
    }

    // MARK: 問い（§5.6・§6.3）

    public func ask(_ request: AskRequest, state: SheetState, confirmed: Bool) -> AsyncStream<AskEvent> {
        let (stream, out) = AsyncStream.makeStream(of: AskEvent.self)
        let task = Task {
            do { try await answer(request, state, confirmed: confirmed, out) } catch { out.yield(LLMError.isOffline(error) ? .queued : .failed(Assistant.describe(error))) }
            out.finish()
        }
        out.onTermination = { _ in task.cancel() }
        return stream
    }

    private func answer(_ request: AskRequest, _ state: SheetState, confirmed: Bool, _ out: AsyncStream<AskEvent>.Continuation) async throws {
        let client = try await assistant.tools().client
        guard let object = state.object(request.card), var card = RSLLM.AskCard(object) else { throw LLMError(.context, "問いのカードが見つかりません") }
        card.turns[0].depth = request.options.contains(.wholeBook) ? .wholeBook : request.options.contains(.deep) ? .deep : .normal
        let context = SheetContextProvider(
            builder: AskContextBuilder(sheet: sheet, book: book(state), region: request.target.rid),
            marks: Dictionary(grouping: request.marks.filter { $0.ref != nil }) { $0.ref! }.mapValues { $0.map { .init($0.number, u: $0.u, v: $0.v) } },
            readImage: request.options.contains(.withoutImages) ? nil : assistant.readImage, picture: request.options.contains(.withoutImages) ? nil : request.picture)
        // シートに書くのは画面の側（`AskCoordinator`）なので、ここでは書かずに受け取るだけにする。
        let kept = Kept(assistant.log(base)), shown = Shown()
        let loop = AskLoop(client: client, sheet: kept, context: context, flushInterval: 86_400)
        let outcome = try await loop.resume(card, turn: 1, options: options(confirmed: confirmed, log: kept)) { text in
            if let event = shown.next(text) { out.yield(event) }
        }
        switch outcome {
        case .done:
            let end = await kept.result
            out.yield(.done(cites: end.cites, model: end.model, xid: end.xid, costUSD: end.costUSD))
        case .queued: out.yield(.queued)
        case .stopped(let excess):
            // `on_exceed: deny` なら、確かめても送れない。
            if await client.budget.limits.onExceed == .deny, excess.items.contains(where: { $0.allowed != nil }) { out.yield(.failed("予算の上限に掛かるので、送りませんでした。" + excess.message)) } else {
                out.yield(.needsConfirm(costUSD: excess.estimateUSD ?? 0))
            }
        case .failed(let error): out.yield(.failed(Assistant.describe(error)))
        }
    }

    /// 答えの終わりに書かれる分を、受け取って取っておく。
    private actor Kept: AskSheet, ExchangeSink {
        struct Result: Sendable { var cites: [String] = [], model = "", xid = "", costUSD: Double? }
        private(set) var result = Result()
        private let log: any ExchangeSink
        init(_ log: any ExchangeSink) { self.log = log }
        func beginGroup(automatic: Bool) -> String { "" }
        func append(_ ops: [OpBody], group: String, lap: Int?) {
            for case .objSet(_, let set) in ops {
                if let v = set["props.cites"]?.arrayValue { result.cites = v.compactMap(\.stringValue) }
                if let v = set["props.a.model"]?.stringValue { result.model = v }
                if let v = set["props.a.xid"]?.stringValue { result.xid = v }
            }
        }
        func append(_ exchange: Exchange) async throws {
            result.costUSD = exchange.costUSD
            try await log.append(exchange)
        }
    }
    /// 答えの全体を、増えた分にする。やり直しで短くなったら、全体を渡す。
    private final class Shown: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""
        func next(_ now: String) -> AskEvent? {
            lock.withLock {
                defer { text = now }
                guard now != text else { return nil }
                return now.hasPrefix(text) ? .delta(String(now.dropFirst(text.count))) : .text(now)
            }
        }
    }
}

extension LLMError {
    static func isOffline(_ error: any Error) -> Bool { (error as? LLMError)?.kind == .offline }
}

extension StoreSheetSession {
    /// このシートの助手。何度呼んでも同じもの。
    public func assistant(_ assistant: Assistant) -> SheetAssistant {
        if let helper { return helper }
        let made = SheetAssistant(assistant, base)
        helper = made
        return made
    }
}

/// 問い 1 つの文脈と、本を引くツール。
struct SheetContextProvider: ContextProvider {
    let builder: AskContextBuilder
    /// 録音中の印（①②）
    var marks: [String: [ContextTarget.Mark]] = [:]
    /// nil なら、絵を付けない
    var readImage: Assistant.ImageReader?
    /// 選んだ手書きの絵
    var picture: Data?
    var tools: [LLMTool] { [.searchBook, .getBlocks, .getFigure] }

    func context(target: [AskTarget], question: AskQuestion, depth: AskDepth) async throws -> AskContext {
        let targets = target.map { ContextTarget(SourceRef($0.ref), marks: marks[$0.ref] ?? []) }
        let c = builder.context(for: targets, wholeBook: depth == .wholeBook)
        return AskContext(card: c.card, pack: c.pack, detail: c.detail, images: c.images.compactMap(image) + (picture.map { [LLMImage(data: $0, mime: "image/png", isReusable: false)] } ?? []), ctx: c.scope, tiers: c.tiers.map(\.rawValue))
    }
    func runTool(_ name: String, _ input: JSONValue) async throws -> [LLMContent] {
        let out = try builder.runTool(name, input)
        return [.text(String(decoding: try out.json.serialized(), as: UTF8.self))] + (out.image.flatMap(image).map { [.image($0)] } ?? [])
    }
    /// まだ iCloud から届いていない絵は、無しで送る（問いを止めない）。
    private func image(_ url: URL) -> LLMImage? { readImage?(url).map { LLMImage(data: $0.data, mime: $0.mime, isReusable: true) } }
}
