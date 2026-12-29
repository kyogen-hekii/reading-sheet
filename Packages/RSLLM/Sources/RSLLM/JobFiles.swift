import Foundation
import RSFormat

/// 経路 B: サブスクリプションの実行役に渡すジョブファイル（§6.2）。問いには使わない。
public struct AgentJobs: Sendable {
    public static let roles: Set<String> = ["typeset", "mindmap", "commentary", "pattern_extract"]
    static let folder = "_system/jobs"

    let files: any SystemFiles
    let now: @Sendable () -> Date
    public init(files: any SystemFiles, now: @escaping @Sendable () -> Date = { Date() }) { self.files = files; self.now = now }

    /// - Parameter request: §6.7 の入力と同じもの
    /// - Returns: `job_id`
    public func submit(role: String, request: JSONValue, prompt: String, sheetID: String, rid: String?, budgetUSD: Double? = nil) async throws -> String {
        guard Self.roles.contains(role) else { throw LLMError(.invalidRequest, "役割 \(role) は agent_session では動かせない") }
        let id = RSID.dated("job", at: now()) + RSID.random(4)
        let v: JSONValue = [
            "job_id": .string(id), "role": .string(role), "created_at": .string(Timestamp.local(now())), "sheet_id": .string(sheetID),
            "rid": rid.map(JSONValue.string) ?? .null, "request": request, "prompt": .string(prompt), "budget_usd": budgetUSD.map(JSONValue.double) ?? .null,
        ]
        try await files.write("\(Self.folder)/inbox/\(id).json", v.prettyPrinted(), expectedHash: nil)
        return id
    }

    /// 結果。まだ無ければ（同期の途中で読めないときも）nil。中身は、API と同じ検証に掛けてから使う。
    public func result(_ id: String) async throws -> Swift.Result<JSONValue, LLMError>? {
        guard let data = try await files.read("\(Self.folder)/out/\(id).json"), let v = try? JSONValue(parsing: data), v["job_id"]?.stringValue == id else { return nil }
        guard v["status"]?.stringValue == "done", let result = v["result"] else {
            return .failure(LLMError(.server, v["error"]?.stringValue ?? "実行役が失敗を返した"))
        }
        return .success(result)
    }
}

/// 送った Batch の記録。`_system/jobs/batch/<batch_id>.json`（§6.2「バッチ ID を jobs/ に記録し、前面に来たときに結果を取りに行く」）。
public struct BatchRecord: Equatable, Sendable {
    public struct Item: Equatable, Sendable {
        /// 結果と突き合わせる名前。交換ログの `xid` にもなる
        public var id: String
        public var sheetID: String
        public var rid: String?
        public var estimateUSD: Double
    }
    public var batchID: String
    public var role: String
    public var model: String
    public var prompt: String?
    public var bookID: String?
    public var sentAt: String
    public var items: [Item]
    /// 結果を取り込み終えたか
    public var isCollected = false

    static let folder = "_system/jobs/batch"

    var json: JSONValue {
        [
            "format": "rs-batch/1", "batch_id": .string(batchID), "role": .string(role), "model": .string(model), "prompt": prompt.map(JSONValue.string) ?? .null,
            "book_id": bookID.map(JSONValue.string) ?? .null, "sent_at": .string(sentAt), "collected": .bool(isCollected),
            "items": .array(items.map {
                ["id": .string($0.id), "sheet_id": .string($0.sheetID), "rid": $0.rid.map(JSONValue.string) ?? .null, "estimate_usd": .double($0.estimateUSD)]
            }),
        ]
    }
    init(batchID: String, role: String, model: String, prompt: String?, bookID: String?, sentAt: String, items: [Item]) {
        self.batchID = batchID; self.role = role; self.model = model; self.prompt = prompt; self.bookID = bookID; self.sentAt = sentAt; self.items = items
    }
    init?(json v: JSONValue) {
        guard v["format"]?.stringValue == "rs-batch/1", let id = v["batch_id"]?.stringValue, let role = v["role"]?.stringValue, let model = v["model"]?.stringValue,
            let at = v["sent_at"]?.stringValue
        else { return nil }
        self.init(batchID: id, role: role, model: model, prompt: v["prompt"]?.stringValue, bookID: v["book_id"]?.stringValue, sentAt: at, items: (v["items"]?.arrayValue ?? []).compactMap {
            guard let id = $0["id"]?.stringValue else { return nil }
            return Item(id: id, sheetID: $0["sheet_id"]?.stringValue ?? "", rid: $0["rid"]?.stringValue, estimateUSD: $0["estimate_usd"]?.doubleValue ?? 0)
        })
        isCollected = v["collected"]?.boolValue ?? false
    }
}

/// 急がない一括の清書（半額）。送ったら記録を残し、前面に来たときに結果を取りに行く。常駐はしない。
public actor BatchJobs {
    public struct Request: Sendable {
        public var sheetID: String
        public var rid: String?
        public var job: LLMJob
        public init(sheetID: String, rid: String?, job: LLMJob) { self.sheetID = sheetID; self.rid = rid; self.job = job }
    }
    public struct Output: Sendable {
        public var item: BatchRecord.Item
        /// 出力の JSON。検証（§6.8）はまだ済んでいない。落ちたら、そのリージョンだけ通常の API でやり直す
        public var result: Swift.Result<JSONValue, LLMError>
        public var exchange: Exchange
    }
    private let client: LLMClient
    private let provider: AnthropicProvider
    private let files: any SystemFiles
    private var held: [String: [Budget.Reservation]] = [:]

    public init(client: LLMClient, provider: AnthropicProvider, files: any SystemFiles) { self.client = client; self.provider = provider; self.files = files }

    /// 見込み（半額）。リージョンごと。
    public func estimate(_ requests: [Request]) async throws -> BulkEstimate {
        var list: [Double] = []
        for r in requests {
            let config = try client.settings.router.config(r.job.role)
            let usage = try await client.estimate(request(r, config)).usage
            // 一括ではキャッシュが当たる保証が無いので、読む分も書く分として数える
            let cold = LLMUsage(input: usage.input, cacheWrite5m: usage.cacheWrite5m, cacheWrite1h: usage.cacheWrite1h + usage.cacheRead, output: usage.output)
            guard let usd = client.settings.prices.cost(cold, model: config.model, batch: true) else {
                throw BudgetStop(excess: BudgetExcess(estimateUSD: nil, items: [.init(limit: .unpriced)]), isDenied: false)
            }
            list.append(usd)
        }
        return BulkEstimate(estimates: list)
    }

    private func request(_ r: Request, _ config: RoleConfig) -> LLMRequest {
        LLMRequest(config, system: r.job.system, messages: [LLMMessage(.user, r.job.content)], outputSchema: r.job.schema)
    }

    /// 予算を確かめて送る。役割は全部同じにする。
    public func submit(_ requests: [Request], options: LLMCallOptions) async throws -> BatchRecord {
        guard let role = requests.first?.job.role, requests.allSatisfy({ $0.job.role == role }) else { throw LLMError(.invalidRequest, "一括には、同じ役割のものを 1 つ以上入れる") }
        let config = try client.settings.router.config(role), bulk = try await estimate(requests)
        switch await client.budget.check(bulk, scope: options.scope) {
        case .allow: break
        case .deny(let e): throw BudgetStop(excess: e, isDenied: true)
        case .confirm(let e):
            guard let confirm = options.confirm, await confirm(e) else { throw BudgetStop(excess: e, isDenied: false) }
        }
        let items = zip(requests, bulk.estimates).map { r, usd in BatchRecord.Item(id: Exchange.newID(), sheetID: r.sheetID, rid: r.rid, estimateUSD: usd) }
        // 取り置いてから送る。送れなければ戻す
        var reservations: [Budget.Reservation] = []
        for i in items { reservations.append(await client.budget.hold(i.estimateUSD, bookID: options.scope.bookID)) }
        let status: AnthropicProvider.BatchStatus
        do { status = try await provider.submitBatch(zip(items, requests).map { ($0.id, request($1, config)) }) } catch {
            for r in reservations { await client.budget.settle(r, usd: nil) }
            throw error
        }
        held[status.id] = reservations
        let record = BatchRecord(
            batchID: status.id, role: role, model: config.model, prompt: requests[0].job.prompt, bookID: options.scope.bookID,
            sentAt: Timestamp.local(client.now()), items: items)
        do { try await files.write("\(BatchRecord.folder)/\(status.id).json", record.json.prettyPrinted(), expectedHash: nil) } catch {
            // 記録が無いと結果を取りに行けないので、取り消す。もう動いた分があるかもしれないので、取り置きは戻さない
            _ = try? await provider.cancelBatch(status.id)
            throw error
        }
        return record
    }

    /// 結果を取り込んでいない記録。起動したときに呼ぶと、見込み額の取り置きも戻す。
    public func pending() async throws -> [BatchRecord] {
        var out: [BatchRecord] = []
        for name in try await files.list(BatchRecord.folder) where name.hasSuffix(".json") {
            guard let data = try await files.read("\(BatchRecord.folder)/\(name)"), let v = try? JSONValue(parsing: data), let r = BatchRecord(json: v), !r.isCollected
            else { continue }
            if held[r.batchID] == nil {
                var list: [Budget.Reservation] = []
                for i in r.items { list.append(await client.budget.hold(i.estimateUSD, bookID: r.bookID, day: String(r.sentAt.prefix(10)))) }
                held[r.batchID] = list
            }
            out.append(r)
        }
        return out
    }

    /// 終わっていれば結果を返し、実費を送った日に数える。まだなら nil。
    public func collect(_ record: BatchRecord, log: (any ExchangeSink)?) async throws -> [Output]? {
        guard try await provider.batchStatus(record.batchID).isEnded else { return nil }
        let results = try await provider.batchResults(record.batchID)
        var out: [Output] = []
        for (n, item) in record.items.enumerated() {
            var usage = LLMUsage(), result: Swift.Result<JSONValue, LLMError>, stopName: String, chars = 0, model = record.model
            switch results[item.id] {
            case .succeeded(let stop, let used)?:
                usage = used
                stopName = stop.reason.name
                if !stop.model.isEmpty { model = stop.model }
                let text = stop.texts.last ?? ""
                chars = text.count
                if stop.reason == .endTurn, let v = try? JSONValue(parsing: text) { result = .success(v) } else {
                    result = .failure(LLMError(stop.reason == .maxTokens ? .outputLimit : stop.reason == .refusal ? .refusal : .invalidOutput, "使える出力が返らなかった（\(stopName)）"))
                }
            case .failed(let e)?:
                result = .failure(e)
                stopName = "error:\(e.kind.rawValue)"
            case nil:
                result = .failure(LLMError(.badResponse, "一括の結果に \(item.id) が無い"))
                stopName = "error:badResponse"
            }
            let prices = client.settings.prices
            let cost = prices.cost(usage, model: model, batch: true) ?? prices.cost(usage, model: record.model, batch: true)
            if let r = held[record.batchID], n < r.count { await client.budget.settle(r[n], usd: cost) }
            let e = Exchange(
                xid: item.id, role: record.role, model: model, prompt: record.prompt, at: record.sentAt, bookID: record.bookID, request: .init(),
                stop: stopName, chars: chars, usage: usage, costUSD: cost, isBatch: true, latency: .init(total: 0))
            await client.budget.markCounted(item.id)
            await client.estimator.learn([e])
            if usage != LLMUsage() { try? await log?.append(e) }
            out.append(Output(item: item, result: result, exchange: e))
        }
        held[record.batchID] = nil
        try await files.update("\(BatchRecord.folder)/\(record.batchID).json") { _ in
            var done = record
            done.isCollected = true
            return try done.json.prettyPrinted()
        }
        return out
    }
}
