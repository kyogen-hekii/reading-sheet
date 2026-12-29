import Foundation
import RSFormat
import RSLLMTestSupport
import Testing
@testable import RSLLM

@Suite("ルーティングと設定")
struct SettingsTests {
    @Test func 既定の割り当て() throws {
        let r = Router.standard
        #expect(try r.config("ask") == RoleConfig(
            role: "ask", provider: "anthropic", model: "claude-fable-5-2", maxTokens: 4000, effort: "high", cacheTTL: .oneHour,
            tools: ["search_book", "get_blocks", "get_figure"], path: nil, fallbacks: ["claude-opus-5-5"]))
        // §6.1 の max_tokens
        let limits = ["ask": 4000, "ask.deep": 16000, "typeset": 32000, "akapen": 16000, "pattern_extract": 32000, "mindmap": 8000, "commentary": 8000,
                      "conclude": 3000, "flow_edit": 3000, "nominate": 2000, "transcribe": 2000]
        #expect(r.roles.mapValues(\.maxTokens) == limits)
        #expect(r.roles.values.allSatisfy { $0.model == "claude-fable-5-2" && $0.effort == "high" })
        #expect(try r.config("typeset").path == "api")
        #expect(try r.config("akapen").fallbacks == [])
        #expect(throws: ConfigError.unknownRole("poem")) { try r.config("poem") }
    }

    /// 書いていない項目は、点の前の役割のものを使う。ツールが違うと、キャッシュの接頭辞が変わってしまう。
    @Test func 深い問いは問いを引き継ぐ() throws {
        let deep = try Router.standard.config("ask.deep")
        #expect(deep.tools == ["search_book", "get_blocks", "get_figure"] && deep.fallbacks == ["claude-opus-5-5"] && deep.maxTokens == 16000)
    }

    @Test func 差し替えと不正な設定() throws {
        let json: JSONValue = [
            "format": "rs-routing/1", "future": 1,
            "roles": ["ask": ["provider": "other", "model": "m-1", "max_tokens": 10, "effort": "low", "cache_ttl": "5m", "note": "知らない項目"]],
        ]
        let c = try Router(json: json).config("ask")
        #expect(c.provider == "other" && c.model == "m-1" && c.effort == "low" && c.cacheTTL == .fiveMinutes && c.fallbacks.isEmpty)
        #expect(throws: ConfigError.self) { try Router(json: ["format": "rs-routing/1", "roles": ["ask": ["provider": "a", "model": "m", "max_tokens": 0]]]) }
        #expect(throws: ConfigError.self) { try Router(data: Data("{".utf8)) }
    }

    @Test func ファイルから読む() async throws {
        let files = MemoryFiles([
            "_system/llm/budget.json": Data(#"{"format":"rs-budget/1","currency":"USD","per_ask":1,"per_region_job":2,"per_sheet_job":3,"per_day":4,"per_book":5,"per_month":6,"on_exceed":"deny"}"#.utf8),
            "_system/llm/routing.json": Data("壊れた".utf8),
            "_system/llm/prompts/ask@2.md": Data("二版".utf8), "_system/llm/prompts/ask@10.md": Data("十版".utf8), "_system/llm/prompts/typeset@1.md": Data("清書".utf8),
            "_system/llm/prompts/memo.txt": Data("関係ない".utf8),
        ])
        let s = try await LLMSettings.load(files)
        #expect(s.budget.perAsk == 1 && s.budget.onExceed == .deny)
        // 読めないものは既定で続け、知らせる
        #expect(s.router == .standard && s.problems.count == 1 && s.problems[0].hasPrefix("routing.json"))
        #expect(s.prompts["ask"]?.name == "ask@10" && s.prompts["ask"]?.text == "十版")
        #expect(s.prompts["typeset"]?.name == "typeset@1" && s.prompts["conclude"]?.name == "conclude@1")
    }

    @Test func 単価() throws {
        let p = Prices.standard
        // §4.14 の交換ログの例: 入力 5,312・キャッシュ読み 37,011・出力 702 で $0.0780
        let usd = try #require(p.cost(LLMUsage(input: 5312, cacheRead: 37011, output: 702), model: "claude-fable-5-2"))
        #expect(abs(usd - 0.0779782) < 1e-9)
        #expect(abs(p.cost(LLMUsage(cacheWrite1h: 37_000), model: "claude-fable-5-2")! - 0.592) < 1e-9)
        #expect(abs(p.cost(LLMUsage(input: 45_000, output: 16_000), model: "claude-fable-5-2", batch: true)! - 0.5) < 1e-9)
        // Haiku は、入力の全体が 10 万トークンを超えると単価が変わる
        #expect(abs(p.cost(LLMUsage(input: 100_000), model: "claude-haiku-5-5")! - 0.01) < 1e-9)
        #expect(abs(p.cost(LLMUsage(input: 1, cacheRead: 100_000), model: "claude-haiku-5-5")! - (0.5 + 100_000 * 0.05) / 1e6) < 1e-12)
        #expect(p.cost(LLMUsage(input: 1), model: "unknown") == nil)
    }

    /// §6.10 の「役割ごとの見込み」の表と合う。
    @Test func 役割ごとの見込み() async throws {
        let client = LLMClient.mock(MockTransport())
        let table = ["ask": 0.114, "typeset": 1.00, "akapen": 0.36, "nominate": 0.068, "mindmap": 0.32, "commentary": 0.224, "transcribe": 0.040, "conclude": 0.072, "flow_edit": 0.108, "pattern_extract": 2.22]
        for (role, usd) in table { #expect(abs(try await client.roughEstimate(role)! - usd) < 0.005, "\(role)") }
        #expect(abs(try await client.roughEstimate("typeset", batch: true)! - 0.5) < 1e-9)
    }

    @Test func 衝突したら重ね直す() async throws {
        let files = MemoryFiles(["a.txt": Data("1".utf8)])
        let once = OneTime { await files.set("a.txt", Data("12".utf8)) }
        // 読んだ後にほかの書き手が変えていたら、読み直した中身に変更を重ねる
        try await RacingFiles(base: files, beforeWrite: { await once.run() }).update("a.txt") { ($0 ?? Data()) + Data("3".utf8) }
        #expect(await files.text("a.txt") == "123")
    }

    @Test func フォルダの外は指せない() async throws {
        let files = FolderFiles(root: FileManager.default.temporaryDirectory.appending(path: "rsllm-" + UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.root) }
        await #expect(throws: SystemFileError.unsafePath("../x")) { try await files.read("../x") }
        try await files.write("a/b.txt", Data("x".utf8), expectedHash: nil)
        await #expect(throws: SystemFileError.conflict("a/b.txt")) { try await files.write("a/b.txt", Data("y".utf8), expectedHash: nil) }
        try await files.append("a/c.jsonl", Data("1\n".utf8))
        try await files.append("a/c.jsonl", Data("2\n".utf8))
        #expect(try await files.read("a/c.jsonl") == Data("1\n2\n".utf8))
        #expect(try await files.list("a") == ["b.txt", "c.jsonl"])
    }
}

actor OneTime {
    private var body: (@Sendable () async -> Void)?
    init(_ body: @escaping @Sendable () async -> Void) { self.body = body }
    func run() async {
        let b = body
        body = nil
        await b?()
    }
}
struct RacingFiles: SystemFiles {
    let base: MemoryFiles
    let beforeWrite: @Sendable () async -> Void
    func read(_ path: String) async throws -> Data? { await base.read(path) }
    func write(_ path: String, _ data: Data, expectedHash: String?) async throws {
        await beforeWrite()
        try await base.write(path, data, expectedHash: expectedHash)
    }
    func append(_ path: String, _ data: Data) async throws { await base.append(path, data) }
    func list(_ path: String) async throws -> [String] { await base.list(path) }
}
