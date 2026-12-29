import Foundation
import RKBible
import RKSheet
import RSAppCore
import RSFormat
import RSLLM
import RSStore

/// Claude を使う道具一式（§6）。アプリで 1 つだけ作る。
///
/// 設定（使うモデル・予算・単価）は `_system/llm/`、型とスキルは `_system/bible/` から読む。
/// API キーは、送るたびに `APIKeySource` から読むだけで、ここには持たない。
public actor Assistant {
    struct Tools: Sendable {
        var client: LLMClient
        var bible: Bible
        var batches: BatchJobs
    }
    /// 使った額と上限（USD）。設定の画面に出す。
    public struct Spending: Sendable {
        public var day: Double, month: Double
        public var limits: BudgetLimits
        /// 仕事ごとの、使うモデル
        public var models: [(role: String, model: String)]
        /// 読めなかった設定ファイル
        public var problems: [String]
    }

    /// 絵を、送れる大きさと形式にする（iOS では縮めて JPEG にする）。読めなければ nil
    public typealias ImageReader = @Sendable (URL) -> (data: Data, mime: String)?

    nonisolated let store: Store
    nonisolated let readImage: ImageReader
    nonisolated let books: BookShelf
    private let files: VaultSystemFiles
    private let device: String
    private let key: APIKeySource
    private let transport: any HTTPTransport
    private let retry: RetryPolicy
    private let ready: @Sendable () async -> Void
    private let bible: Bible
    /// 使った額。設定を読み直しても、送っている最中の分を数え落とさないように、作り直さない
    private let budget = Budget()
    private var making: Task<Tools, any Error>?

    public init(_ storage: Storage, books: BookShelf, device: String, key: APIKeySource, transport: any HTTPTransport = URLSessionTransport(), retry: RetryPolicy = RetryPolicy(),
                image: @escaping ImageReader = Assistant.asIs, ready: @escaping @Sendable () async -> Void = {}) {
        readImage = image; self.ready = ready
        store = storage.store; self.books = books; self.device = device; self.key = key; self.transport = transport; self.retry = retry
        files = VaultSystemFiles(storage)
        bible = Bible(files: files, device: device)
    }

    /// 道具を用意する。初めてのときと、設定が変わった後だけ、ファイルを読む。
    func tools() async throws -> Tools {
        if let making { return try await making.value }
        let task = Task { try await make() }
        making = task
        do { return try await task.value } catch {
            // 保存場所に届かなかっただけかもしれない。次に使うときに、もう一度試す。
            making = nil
            throw error
        }
    }
    private func make() async throws -> Tools {
        // 起動してすぐに頼まれたら、保存場所を開き終えるまで待つ。
        await ready()
        let settings = try await LLMSettings.load(files)
        let provider = AnthropicProvider(transport: transport, key: key)
        await budget.configure(limits: settings.budget, prices: settings.prices)
        let client = LLMClient(providers: ["anthropic": provider], settings: settings, budget: budget, refs: FileRefs(files: files), retry: retry)
        for (bookID, data) in try store.exchangeLogs() { await client.load(Exchange.readLines(data).exchanges, bookID: bookID) }
        for name in try await files.list(Self.logs) {
            if let data = try await files.read("\(Self.logs)/\(name)") { await client.load(Exchange.readLines(data).exchanges) }
        }
        try await bible.installDefaults()
        return Tools(client: client, bible: bible, batches: BatchJobs(client: client, provider: provider, files: files))
    }

    /// 設定・型・保存場所のどれかが変わった。次に使うときに読み直す。
    public func reload() { making = nil }

    /// ファイルのまま送る。
    public static let asIs: ImageReader = { url in
        let types = ["png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "webp": "image/webp", "gif": "image/gif"]
        guard let mime = types[url.pathExtension.lowercased()], let data = try? Data(contentsOf: url) else { return nil }
        return (data, mime)
    }

    // MARK: 予算

    public func spending() async throws -> Spending {
        let client = try await tools().client
        let models = ["ask", "conclude", "typeset", "akapen", "tidy", "transcribe"].compactMap { role in (try? client.settings.router.config(role)).map { (role: role, model: $0.model) } }
        return Spending(day: await budget.total(.day), month: await budget.total(.month), limits: await budget.limits, models: models, problems: client.settings.problems)
    }
    public func spent(on bookID: String) async throws -> Double { await (try tools()).client.budget.total(.book, bookID: bookID) }

    /// 予算の上限を変える（`_system/llm/budget.json`）。ほかの端末にも効く。
    public func setBudget(_ change: @escaping @Sendable (inout BudgetLimits) -> Void) async throws {
        try await files.update("\(LLMSettings.folder)/budget.json") { data in
            let old = try data.map { try JSONValue(parsing: $0) } ?? BudgetLimits.standard.json
            var limits = try BudgetLimits(json: old), object = old.objectValue ?? JSONObject()
            change(&limits)
            // 知らない項目は、そのまま残す。
            for m in limits.json.objectValue?.members ?? [] { object[m.key] = m.value }
            let next = JSONValue.object(object)
            _ = try BudgetLimits(json: next)
            return try next.prettyPrinted()
        }
        reload()
    }

    /// キーが使えるかを確かめる。本文は送らず、費用もかからない（トークン数を数えるだけ）。
    public func checkKey() async -> String? {
        do {
            let client = try await tools().client
            _ = try await client.countTokens(LLMRequest(try client.settings.router.config("ask"), messages: [.user("。")]))
            return nil
        } catch { return Self.describe(error) }
    }

    // MARK: シートに属さない仕事

    /// シートに属さない（または、もう閉じたシートの）交換ログ。端末ごとに 1 つ
    static let logs = LLMSettings.folder + "/logs"
    nonisolated func log(_ sheet: RSStore.SheetSession?) -> any ExchangeSink { Log(sheet: sheet, files: files, path: "\(Self.logs)/\(device).jsonl") }
    private struct Log: ExchangeSink {
        var sheet: RSStore.SheetSession?, files: VaultSystemFiles, path: String
        func append(_ exchange: Exchange) async throws {
            // 答えを待つ間にシートが閉じられても、使った額は数え落とさない。
            if let sheet, (try? sheet.appendExchange(exchange.json)) != nil { return }
            try await files.append(path, exchange.json.serialized() + Data([0x0A]))
        }
    }

    /// 手書きの文字起こし。
    public func transcribe(_ png: Data) async throws -> String {
        try await tools().client.transcribe(png, options: LLMCallOptions(log: log(nil))).value.text
    }

    // MARK: 型の改訂の提案（§7.8・§7.9）

    public func openProposals() async throws -> [Proposal] { await (try tools()).bible.openProposals }
    /// 骨格を変える提案の、前と後。骨格の提案でなければ nil
    public func skeletons(_ p: Proposal) async throws -> (before: Skeleton, after: Skeleton)? { try await (try tools()).bible.skeletons(p) }
    public func decide(_ id: String, approve: Bool) async throws {
        let bible = try await tools().bible
        _ = approve ? try await bible.approve(id) : try await bible.reject(id)
    }

    /// 名前の整えが済んでいない型を、順に整える。つながらなくなったら、そこでやめる。
    /// - Returns: 1 つでも変わったか
    @discardableResult public func tidyPending() async -> Bool {
        guard let tools = try? await tools() else { return false }
        var changed = false
        for id in await tools.bible.untidy {
            do { try await tools.bible.tidy(id, client: tools.client, options: LLMCallOptions(log: log(nil))); changed = true } catch let e as LLMError where e.kind != .refusal { break } catch { continue }
        }
        return changed
    }

    // MARK: 画面に出す文

    public static func describe(_ error: any Error) -> String {
        switch error {
        case let e as LLMError:
            switch e.kind {
            case .missingKey: return "API キーがまだ入っていません。設定の「API キーと予算」で入れてください"
            case .authentication: return "API キーが違うか、取り消されています。設定の「API キーと予算」で入れ直してください"
            case .billing: return "Claude のアカウントの残高か支払い方法を確かめてください"
            case .spendLimit: return "Claude のアカウントに決めてある、今月の上限に達しています"
            case .permission: return "この API キーでは、選んだモデルを使えません"
            case .rateLimited, .overloaded, .server: return "Claude が混み合っています。少し待って、もう一度試してください"
            case .offline: return "ネットワークにつながっていません"
            case .stalled, .connection: return "通信が途中で切れました。もう一度試してください"
            case .refusal: return "この内容には答えられない、と返ってきました"
            case .outputLimit: return "答えが長すぎて、途中で切れました"
            case .contextLimit, .tooLarge: return "送る内容が長すぎます。範囲を狭くして試してください"
            case .cancelled: return "やめました"
            case .budget: return e.message
            case .context: return e.message
            case .invalidRequest, .notFound, .conflict, .badResponse, .invalidOutput: return "うまく受け取れませんでした（\(e.message)）"
            }
        case let e as BudgetStop: return (e.isDenied ? "予算の上限に掛かるので、送りませんでした。" : "") + e.excess.message
        case let e as JobFailure: return "返ってきた内容が決まりに合わず、使えませんでした" + (e.issues.first.map { "（\($0)）" } ?? "")
        case BibleError.unknownPattern: return "その型が見つかりません"
        case BibleError.unknownProposal, BibleError.decided: return "この提案は、もう決まっています"
        case BibleError.stale: return "型が変わっていて、この提案はもう当てられません"
        case BibleError.conflict: return "同じ所が、ほかで変えられていました"
        case BibleError.invalid(let issues): return issues.first?.message ?? "内容が決まりに合いません"
        case ConfigError.invalid(let name, _): return "設定ファイル \(name) を読めません"
        default: return StoreSheetSession.describe(error)
        }
    }
}

extension BudgetLimits {
    var json: JSONValue {
        [
            "format": "rs-budget/1", "currency": "USD", "per_ask": .double(perAsk), "per_region_job": .double(perRegionJob), "per_sheet_job": .double(perSheetJob), "per_day": .double(perDay), "per_book": .double(perBook),
            "per_month": .double(perMonth), "on_exceed": .string(onExceed.rawValue),
        ]
    }
}
