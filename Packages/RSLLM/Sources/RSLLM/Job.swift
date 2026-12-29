import Foundation
import RSFormat

/// 構造化出力を返すジョブ（清書・赤ペン・型の整え・結論など。§6.7）。
public struct LLMJob: Sendable {
    public var role: String
    /// 交換ログに残すプロンプトの版（`akapen@1`）
    public var prompt: String?
    public var system: [LLMSystemText]
    public var content: [LLMContent]
    /// 平坦な wire のスキーマ。同じプロンプトの版の間は変えない（変えるとキャッシュが無効になる）
    public var schema: JSONValue
    public var summary: Exchange.Request
    public init(role: String, prompt: String?, system: [LLMSystemText], content: [LLMContent], schema: JSONValue, summary: Exchange.Request = .init()) {
        self.role = role; self.prompt = prompt; self.system = system; self.content = content; self.schema = schema; self.summary = summary
    }
}

/// 検証を 2 回とも通らなかった（§6.8 の Job.Error）。
public struct JobFailure: Error, Equatable, Sendable {
    public var issues: [String]
    public init(issues: [String]) { self.issues = issues }
}

extension LLMClient {
    /// 送って、停止理由と中身を確かめる。検証に落ちたら、問題の一覧を付けて 1 回だけやり直す（§6.8）。
    /// - Parameter read: 出力を読む。使えなければ `JobFailure` を投げる（文言はそのまま再試行の user ターンに載る）
    public func run<T: Sendable>(_ job: LLMJob, options: LLMCallOptions, read: @Sendable (JSONValue) throws -> T) async throws -> (value: T, exchange: Exchange) {
        let call = try LLMCall(self, role: job.role, prompt: job.prompt, options: options)
        do {
            var request = LLMRequest(try settings.router.config(job.role), system: job.system, messages: [LLMMessage(.user, job.content)], outputSchema: job.schema)
            for isLast in [false, true] {
                let stop = try await call.send(request)
                let text = stop.texts.last ?? ""
                var issues: [String]
                switch stop.reason {
                case .schemaFailed: issues = ["出力がスキーマどおりにならなかった"]
                case .refusal: throw LLMError(.refusal, "この内容には答えられないと返ってきた")
                case .maxTokens: throw LLMError(.outputLimit, "出力の上限で切れた")
                case .contextWindow: throw LLMError(.contextLimit, "送る内容が長すぎる")
                default:
                    guard let v = try? JSONValue(parsing: text) else {
                        issues = ["出力が JSON として読めない"]
                        break
                    }
                    do {
                        let value = try read(v)
                        let e = await call.finish(stop: stop.reason.name, summary: job.summary, chars: text.count)
                        return (value, e)
                    } catch let e as JobFailure { issues = e.issues }
                }
                if isLast { throw JobFailure(issues: issues) }
                // スキーマに落ちた応答は会話に残せないので、同じ要求をもう一度送る
                if stop.reason != .schemaFailed {
                    request.messages.append(LLMMessage(.assistant, stop.content))
                    request.messages.append(.user("出力に次の問題がある。全部直して、同じ形でもう一度、全体を返すこと。\n" + issues.map { "- \($0)" }.joined(separator: "\n")))
                }
            }
            throw JobFailure(issues: [])  // ここには来ない
        } catch {
            await call.finish(stop: Self.stopName(error), summary: job.summary)
            throw error
        }
    }

    static func stopName(_ error: any Error) -> String {
        switch error {
        case let e as LLMError: return "error:\(e.kind.rawValue)"
        case is JobFailure: return "error:invalidOutput"
        case is BudgetStop: return "error:budget"
        default: return "error"
        }
    }
}
