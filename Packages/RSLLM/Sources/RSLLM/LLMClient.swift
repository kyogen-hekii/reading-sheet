import Foundation
import RSFormat

/// 再試行の決まり（§6.9）。
public struct RetryPolicy: Sendable {
    /// 混雑・障害のときの、1 つのモデルでの再試行の回数
    public var retries = 3
    /// 止まった・切れたときの再試行の回数。途中まで生成した分も課金されるので少なくする
    public var reconnects = 1
    /// 最初の待ち時間（秒）。1 回ごとに倍にする
    public var baseDelay = 1.0
    /// これより長く待つように言われたら、待たずに次（予備のモデルかエラー）へ進む
    public var maxDelay = 60.0
    /// 予備のモデルを使うか（設定で無効にできる。U-5）
    public var usesFallbackModels = true
    /// 待つ操作。試験で差し替える
    public var sleep: @Sendable (Double) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
    public init() {}

    func delay(_ attempt: Int, _ error: LLMError) -> Double? {
        let wait = max(error.retryAfter ?? 0, baseDelay * pow(2, Double(attempt)))
        return wait <= maxDelay ? wait : nil
    }
}

/// 1 回の操作に共通するもの。
public struct LLMCallOptions: Sendable {
    public var scope: BudgetScope
    /// 交換ログの書き先。nil なら書かない
    public var log: (any ExchangeSink)?
    /// 上限を超えたときに、見込み額と理由を出して確かめる。nil なら確かめずに `BudgetStop` を投げる（送らない）
    public var confirm: (@Sendable (BudgetExcess) async -> Bool)?
    public init(scope: BudgetScope = BudgetScope(), log: (any ExchangeSink)? = nil, confirm: (@Sendable (BudgetExcess) async -> Bool)? = nil) {
        self.scope = scope; self.log = log; self.confirm = confirm
    }
}

/// Claude を呼ぶ窓口（§3.4 の RSLLM）。
///
/// 送る前に予算を確かめ、混雑なら待って送り直し、だめなら予備のモデルに替え、使った分を記録する。
public final class LLMClient: Sendable {
    public let settings: LLMSettings
    public let budget: Budget
    public let estimator: Estimator
    let providers: [String: any LLMProvider]
    let refs: FileRefs
    let retry: RetryPolicy
    let now: @Sendable () -> Date

    /// - Parameter providers: routing.json の `provider` の名前 → アダプタ
    public init(
        providers: [String: any LLMProvider], settings: LLMSettings = LLMSettings(), budget: Budget? = nil, refs: FileRefs = FileRefs(files: nil),
        retry: RetryPolicy = RetryPolicy(), now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.providers = providers; self.settings = settings; self.refs = refs; self.retry = retry; self.now = now
        self.budget = budget ?? Budget(limits: settings.budget, prices: settings.prices, now: now)
        estimator = Estimator(now: now)
    }

    /// 起動したときに、全部のシートの交換ログを渡す（使った額と、出力の実績の平均）。
    public func load(_ exchanges: [Exchange], bookID: String? = nil) async {
        await budget.load(exchanges, bookID: bookID)
        await estimator.learn(exchanges)
    }

    func provider(_ role: String) throws -> any LLMProvider {
        let name = try settings.router.config(role).provider
        guard let p = providers[name] else { throw ConfigError.unknownProvider(name) }
        return p
    }

    // MARK: §3.4 の操作

    /// 再試行と予備のモデルを含むストリーム。予算は見ない（見るのは `LLMCall`）。
    public func stream(_ request: LLMRequest) -> LLMEventStream {
        let (stream, out) = LLMEventStream.makeStream()
        let task = Task {
            do {
                try await run(request, out)
                out.finish()
            } catch {
                let e = LLMError(transport: error)
                out.yield(.error(e))
                out.finish(throwing: e)
            }
        }
        out.onTermination = { _ in task.cancel() }
        return stream
    }

    private func run(_ request: LLMRequest, _ out: LLMEventStream.Continuation) async throws {
        let provider = try provider(request.role)
        let spare = retry.usesFallbackModels ? try settings.router.config(request.role).fallbacks.filter { $0 != request.model } : []
        var models = [request.model] + spare
        var r = request, attempt = 0, inlineImages = false
        while true {
            r.model = models[0]
            let (sending, usedFiles) = try await prepare(r, provider, inline: inlineImages)
            do {
                var stopped = false
                for try await event in provider.stream(sending) {
                    if case .error = event { continue }  // 続けて投げられる
                    if case .stop = event { stopped = true }
                    out.yield(event)
                }
                try Task.checkCancellation()
                guard stopped else { throw LLMError(.connection, "応答が途中で切れた") }
                return
            } catch {
                let e = LLMError(transport: error)
                if Task.isCancelled { throw LLMError(.cancelled, "取り消した") }
                if !usedFiles.isEmpty, e.kind == .notFound || e.kind == .invalidRequest {
                    // 上げたファイルが消えている（キーのワークスペースが変わったなど）。中身を直接送ってやり直す
                    try? await refs.forget(usedFiles)
                    inlineImages = true
                } else {
                    let limit = e.kind == .stalled || e.kind == .connection ? retry.reconnects : retry.retries
                    if e.isRetryable, attempt < limit, let wait = retry.delay(attempt, e) {
                        attempt += 1
                        try await retry.sleep(wait)
                    } else if e.allowsFallback, models.count > 1 {
                        models.removeFirst()
                        attempt = 0
                    } else { throw e }
                }
                out.yield(.restarted(model: models[0], because: e))
            }
        }
    }

    /// 何度も使う画像を file_id に替える。上げられなければ base64 のまま送る（§6.5）。
    private func prepare(_ r: LLMRequest, _ provider: any LLMProvider, inline: Bool) async throws -> (LLMRequest, Set<String>) {
        guard !inline else { return (r, []) }
        var used: Set<String> = []
        func convert(_ list: [LLMContent]) async throws -> [LLMContent] {
            var out: [LLMContent] = []
            for c in list {
                switch c {
                case .image(let i) where i.isReusable:
                    if let ref = try await file(i.data, mime: i.mime, provider) {
                        used.insert(ref.id)
                        out.append(.file(id: ref.id))
                    } else { out.append(c) }
                case let .toolResult(id, content, isError): out.append(.toolResult(id: id, content: try await convert(content), isError: isError))
                default: out.append(c)
                }
            }
            return out
        }
        var r = r
        for i in r.messages.indices { r.messages[i].content = try await convert(r.messages[i].content) }
        return (r, used)
    }

    private func file(_ data: Data, mime: String, _ provider: any LLMProvider) async throws -> FileRefs.Ref? {
        let sha = Digest.sha256Hex(data)
        if let known = try? await refs.ref(sha) { return known }
        do {
            // 名前には中身のハッシュだけを使う（書名や図の題を、提供者の側のファイル名に残さない）
            let up = try await provider.uploadFile(data, mime: mime, name: "\(sha.prefix(16)).\(mime.split(separator: "/").last ?? "bin")")
            let ref = FileRefs.Ref(id: up.id, mime: mime, bytes: up.bytes)
            try? await refs.remember(sha, ref)
            return ref
        } catch let e as LLMError where [.offline, .authentication, .missingKey, .cancelled].contains(e.kind) {
            throw e  // 本文を送っても同じ理由で失敗する
        } catch { return nil }
    }

    /// 画像などを 1 回だけ上げる（§3.4）。上げてあればその参照を返す。
    public func uploadFile(_ data: Data, mime: String, role: String = "ask") async throws -> FileRefs.Ref {
        guard let ref = try await file(data, mime: mime, provider(role)) else { throw LLMError(.badResponse, "ファイルを上げられなかった") }
        return ref
    }

    /// 入力のトークン数。file_id で指した画像は数えられないので、画像は base64 のまま渡す。
    public func countTokens(_ request: LLMRequest) async throws -> Int { try await provider(request.role).countTokens(request) }

    /// 送る前の見込み（トークン数と USD）。単価の分からないモデルなら USD は nil。
    public func estimate(_ request: LLMRequest) async throws -> (usage: LLMUsage, usd: Double?) {
        let provider = try provider(request.role)
        let usage: LLMUsage
        do {
            usage = try await estimator.estimate(request) { try await provider.countTokens($0) }
        } catch let e as LLMError where [.offline, .authentication, .permission, .missingKey, .cancelled].contains(e.kind) {
            throw e
        } catch {
            usage = await estimator.rough(request.role)  // 数えられなければ、設計の表で見込む
        }
        return (usage, settings.prices.cost(usage, model: request.model))
    }

    /// チップに出す概算（USD）。通信しない。
    public func roughEstimate(_ role: String, batch: Bool = false) async throws -> Double? {
        settings.prices.cost(await estimator.rough(role), model: try settings.router.config(role).model, batch: batch)
    }
}

/// 1 つの `xid`。ツールの往復や検証の後の再試行で何度か送っても、交換ログは 1 行にまとめる。
public actor LLMCall {
    public nonisolated let xid = Exchange.newID()
    public nonisolated let role: String
    private let client: LLMClient
    private var options: LLMCallOptions
    private let prompt: String?
    private let startedAt: Date
    private var usage = LLMUsage()
    private var cost: Double? = 0
    private var firstText: Date?
    /// 最後に使ったモデル。予備に替わったら、同じ会話の続きもそのモデルに送る
    public private(set) var model: String

    public init(_ client: LLMClient, role: String, prompt: String?, options: LLMCallOptions) throws {
        self.client = client; self.role = role; self.prompt = prompt; self.options = options
        startedAt = client.now()
        model = try client.settings.router.config(role).model
    }

    public var costUSD: Double? { cost }

    /// 予算を確かめてから 1 回送り、終わりまで受け取る。`usage` は記録済み。
    /// - Parameter onEvent: 本文の断片など。`.restarted` が来たら、それまでの本文は捨てる
    public func send(_ request: LLMRequest, onEvent: @Sendable (LLMEvent) async -> Void = { _ in }) async throws -> LLMStop {
        var request = request
        request.model = model
        let usd = try await client.estimate(request).usd
        let held = try await reserve(usd)
        var last = LLMUsage(), sum = 0.0, unpriced = false
        func commit() {
            usage = usage + last
            if let c = client.settings.prices.cost(last, model: model) { sum += c } else { unpriced = true }
            last = LLMUsage()
        }
        var stop: LLMStop?
        var failure: LLMError?
        do {
            for try await event in client.stream(request) {
                switch event {
                case .usage(let u): last = u
                case .textDelta: if firstText == nil { firstText = client.now() }
                case .restarted(let next, _):
                    commit()  // やり直す前の分も課金されている
                    model = next
                case .stop(let s): stop = s
                default: break
                }
                await onEvent(event)
            }
        } catch { failure = LLMError(transport: error) }
        // 取り消されると、ストリームは何も投げずに終わる
        if stop == nil, failure == nil { failure = LLMError(.cancelled, "取り消した") }
        commit()
        await client.budget.settle(held, usd: sum)
        cost = unpriced ? nil : cost.map { $0 + sum }
        if let failure { throw failure }
        request.model = model
        await client.estimator.sent(request)
        return stop!
    }

    private func reserve(_ usd: Double?) async throws -> Budget.Reservation {
        while true {
            switch await client.budget.reserve(role, estimateUSD: usd, spentUSD: cost ?? 0, scope: options.scope) {
            case .allowed(let r):
                options.scope.alwaysConfirm = false  // 確かめるのは最初の 1 回だけ
                return r
            case .deny(let e): throw BudgetStop(excess: e, isDenied: true)
            case .confirm(let e):
                guard let confirm = options.confirm, await confirm(e) else { throw BudgetStop(excess: e, isDenied: false) }
                options.scope.confirmed.formUnion(e.limits)
            }
        }
    }

    /// 交換ログに 1 行書いて閉じる。成功しても失敗しても 1 度だけ呼ぶ。
    @discardableResult
    public func finish(stop: String, summary: Exchange.Request, oid: String? = nil, chars: Int = 0, sttFinalMS: Int? = nil) async -> Exchange {
        func ms(_ d: Date) -> Int { Int((d.timeIntervalSince(startedAt) * 1000).rounded()) }
        let e = Exchange(
            xid: xid, role: role, model: model, prompt: prompt, at: Timestamp.local(startedAt), bookID: options.scope.bookID, request: summary,
            stop: stop, oid: oid, chars: chars, usage: usage, costUSD: cost,
            latency: .init(sttFinal: sttFinalMS, ttft: firstText.map(ms), total: ms(client.now())))
        await client.budget.markCounted(xid)
        await client.estimator.learn([e])
        // 送ってもいないもの（予算で止めた、オフライン）は書かない。書けなくても、答えは失わない
        if usage != LLMUsage() || stop == "end_turn" { try? await options.log?.append(e) }
        return e
    }
}
