import Foundation
import RSFormat

/// 問いの対象（§5.6）。`qa` オブジェクトの `targets[]` になる。
public struct AskTarget: Equatable, Sendable {
    public var kind: String
    /// `kocr://…`・`rs://…`・`obj:…`
    public var ref: String
    public init(kind: String, ref: String) { self.kind = kind; self.ref = ref }
    var json: JSONValue { ["kind": .string(kind), "ref": .string(ref)] }
}

public struct AskQuestion: Equatable, Sendable {
    public var text: String
    /// 音声から起こしたときの `{engine, conf}`
    public var stt: JSONValue?
    /// 話し終わりから書き起こしの確定まで
    public var sttFinalMS: Int?
    public init(_ text: String, stt: JSONValue? = nil, sttFinalMS: Int? = nil) { self.text = text; self.stt = stt; self.sttFinalMS = sttFinalMS }
}

public enum AskDepth: Equatable, Sendable {
    case normal
    /// カードの⋯「深く」
    case deep
    /// ⋯「本全体で」。送る前に必ず見込み額を確かめる（§6.4 の T4）
    case wholeBook

    var role: String { self == .normal ? "ask" : "ask.deep" }
    /// ツールを呼べる回数（§6.3）
    var toolLimit: Int { self == .normal ? 2 : 4 }
}

/// 組み立てた文脈（§6.3・§6.4）。
public struct AskContext: Sendable {
    /// 変わりにくいものから順に: 本のカード（T3）、章パック（T2。無ければ nil）
    public var card: String?
    public var pack: String?
    /// 対象と近傍（T0・T1）の JSON
    public var detail: JSONValue
    public var images: [LLMImage]
    /// 交換ログに残す、入れた範囲の URI と層
    public var ctx: [String]
    public var tiers: [String]
    public init(card: String? = nil, pack: String? = nil, detail: JSONValue, images: [LLMImage] = [], ctx: [String] = [], tiers: [String] = []) {
        self.card = card; self.pack = pack; self.detail = detail; self.images = images; self.ctx = ctx; self.tiers = tiers
    }
}

/// 継ぎ目の 1 つ（§3.2）。コアは本の構造を知らないので、文脈の組み立てとツールの中身は読書パックが受け持つ。
public protocol ContextProvider: Sendable {
    func context(target: [AskTarget], question: AskQuestion, depth: AskDepth) async throws -> AskContext
    /// ツールの定義。routing.json の `tools` にある名前だけを、その順番で送る
    var tools: [LLMTool] { get }
    /// ツールを実行する。投げた誤りは、文言を添えてモデルに返す
    func runTool(_ name: String, _ input: JSONValue) async throws -> [LLMContent]
}

/// 問答カードを入れる場所（`RKSheet.insertPosition`。§5.6）。
public struct AskPlacement: Equatable, Sendable {
    public var rid: String
    public var anchor: Anchor
    public var size: [Double]
    public var z: String
    public var lap: Int?
    /// 版のあるリージョンでの差し込み先（`ed.insert`）。無ければアンカーだけで置く
    public var insertion: Insertion?
    public struct Insertion: Equatable, Sendable {
        public var eid: String
        public var after: String?
        public init(eid: String, after: String?) { self.eid = eid; self.after = after }
    }
    public init(rid: String, anchor: Anchor, size: [Double], z: String, lap: Int? = nil, insertion: Insertion? = nil) {
        self.rid = rid; self.anchor = anchor; self.size = size; self.z = z; self.lap = lap; self.insertion = insertion
    }
}

/// op の書き先。アプリでは `SheetSession.append` につなぐ。
public protocol AskSheet: Sendable {
    /// undo の単位を始める。`automatic` は、待ち行列から送り直すときのように、ユーザーの行為ではないもの
    func beginGroup(automatic: Bool) async -> String
    func append(_ ops: [OpBody], group: String, lap: Int?) async throws
}

/// 1 枚のカードの中の問答。最初の 1 組は `props.q`・`props.a`、続きは `props.turns.<番号>.q`・`.a`（番号は 2 から）。
public struct AskCard: Equatable, Sendable {
    public struct Turn: Equatable, Sendable {
        public var number: Int
        public var question: AskQuestion
        public var answer: String
        public var state: String
        public var xid: String?
        /// `max_tokens` なら、カードに「続きを書く」を出す
        public var stop: String?
        /// 前に失敗した理由
        public var err: String?
        public var depth: AskDepth
    }
    public var oid: UUID
    public var lap: Int?
    public var targets: [AskTarget]
    public var cites: [String]
    public var turns: [Turn]

    public init?(_ object: SheetObject) {
        guard object.kind == "qa" else { return nil }
        self.init(oid: object.oid, lap: object.lap, props: object.props)
    }

    public init?(oid: UUID, lap: Int?, props: JSONObject) {
        guard let first = Self.turn(1, props) else { return nil }
        self.oid = oid
        self.lap = lap
        targets = (props["targets"]?.arrayValue ?? []).compactMap { t in
            t["ref"]?.stringValue.map { AskTarget(kind: t["kind"]?.stringValue ?? "", ref: $0) }
        }
        cites = (props["cites"]?.arrayValue ?? []).compactMap(\.stringValue)
        let rest = (props["turns"]?.objectValue?.members ?? []).compactMap { m in Int(m.key).flatMap { n in m.value.objectValue.flatMap { Self.turn(n, $0) } } }
        turns = [first] + rest.sorted { $0.number < $1.number }
    }

    private static func turn(_ n: Int, _ o: JSONObject) -> Turn? {
        guard let text = o["q"]?["text"]?.stringValue else { return nil }
        let a = o["a"]
        let depth: AskDepth
        switch a?["depth"]?.stringValue {
        case "deep": depth = .deep
        case "book": depth = .wholeBook
        default: depth = .normal
        }
        return Turn(
            number: n, question: AskQuestion(text, stt: o["q"]?["stt"]), answer: a?["smd"]?.stringValue ?? "", state: a?["state"]?.stringValue ?? "",
            xid: a?["xid"]?.stringValue, stop: a?["stop"]?.stringValue, err: a?["err"]?.stringValue, depth: depth)
    }

    static func path(_ n: Int) -> String { n == 1 ? "props" : "props.turns.\(n)" }
}

public enum AskOutcome: Equatable, Sendable {
    case done
    /// 待ち行列に入れるもの（オフライン、途中で裏に回った）
    case queued
    /// 予算の確認で止まった。カードは `queued` のまま残り、ユーザーが確かめれば送れる
    case stopped(BudgetExcess)
    case failed(LLMError)
}

/// 問いの汎用ループ（§3.4・§6.3）: 対象 → 文脈 → 答えのオブジェクト。
///
/// カードは送る前に作るので、通信できなくても、途中で落ちても、問いと受け取った分はシートに残る。
public struct AskLoop: Sendable {
    let client: LLMClient
    let sheet: any AskSheet
    let context: any ContextProvider
    /// 受け取った本文をシートに書く間隔（秒）
    let flushInterval: Double

    public init(client: LLMClient, sheet: any AskSheet, context: any ContextProvider, flushInterval: Double = 1) {
        self.client = client; self.sheet = sheet; self.context = context; self.flushInterval = flushInterval
    }

    /// 新しい問い。カードを作って答えを流し込む。
    /// - Parameter onText: 画面用。そのときまでの本文の全体
    public func run(
        _ target: [AskTarget], _ question: AskQuestion, at place: AskPlacement, depth: AskDepth = .normal, options: LLMCallOptions,
        onText: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> (card: AskCard, outcome: AskOutcome) {
        let oid = UUID(), group = await sheet.beginGroup(automatic: false)
        let props: JSONObject = [
            "q": Self.json(question), "a": Self.waiting(depth), "targets": .array(target.map(\.json)), "cites": [], "vis": "shown", "locked": false,
        ]
        var ops: [OpBody] = [.objAdd(ObjectAdd(oid: oid, kind: "qa", rid: place.rid, anchor: place.anchor, size: place.size, z: place.z, props: props))]
        if let i = place.insertion {
            ops.append(.edInsert(EditionInsert(rid: place.rid, eid: i.eid, iid: "i-" + RSID.random(8), after: i.after, kind: "qa", ref: oid, height: nil)))
        }
        try await sheet.append(ops, group: group, lap: place.lap)
        var card = AskCard(oid: oid, lap: place.lap, props: props)!
        card.turns[0].question = question  // 聞き取りにかかった時間は、カードには書かずログにだけ残す
        return (card, try await answer(card, turn: card.turns[0], group: group, options: options, onText: onText))
    }

    /// 続けて問う。同じカードに積む。
    public func followUp(
        _ card: AskCard, _ question: AskQuestion, depth: AskDepth = .normal, options: LLMCallOptions, onText: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> AskOutcome {
        let n = card.turns.last!.number + 1, group = await sheet.beginGroup(automatic: false)
        try await sheet.append(
            [.objSet(oid: card.oid, set: [AskCard.path(n): ["q": Self.json(question), "a": Self.waiting(depth)]])], group: group, lap: card.lap)
        var card = card
        card.turns.append(.init(number: n, question: question, answer: "", state: "queued", xid: nil, stop: nil, err: nil, depth: depth))
        return try await answer(card, turn: card.turns.last!, group: group, options: options, onText: onText)
    }

    /// 作り直し（↻）。前の答えは `props.history.<xid>` に残す。`depth` を変えれば「深く」「本全体で」になる。
    public func regenerate(
        _ card: AskCard, turn number: Int, depth: AskDepth? = nil, options: LLMCallOptions, onText: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> AskOutcome {
        guard var turn = card.turns.first(where: { $0.number == number }) else { throw LLMError(.invalidRequest, "\(number) 番目の問答が無い") }
        let group = await sheet.beginGroup(automatic: false)
        if !turn.answer.isEmpty {
            let old: JSONValue = ["turn": JSONValue(number), "smd": .string(turn.answer)]
            try await sheet.append([.objSet(oid: card.oid, set: ["props.history.\(turn.xid ?? "x-" + RSID.random(8))": old])], group: group, lap: card.lap)
        }
        turn.answer = ""
        if let depth { turn.depth = depth }
        return try await answer(card, turn: turn, group: group, options: options, onText: onText)
    }

    /// 「続きを書く」。出力の上限で切れた答えの続きを、同じ所に足す（§6.9）。
    public func continueAnswer(_ card: AskCard, turn number: Int, options: LLMCallOptions, onText: @escaping @Sendable (String) -> Void = { _ in }) async throws -> AskOutcome {
        guard let turn = card.turns.first(where: { $0.number == number }), !turn.answer.isEmpty else { throw LLMError(.invalidRequest, "続きを書く答えが無い") }
        return try await answer(card, turn: turn, continuing: true, group: await sheet.beginGroup(automatic: false), options: options, onText: onText)
    }

    /// `queued` の問いを送る（待ち行列から呼ぶ）。途中まで受け取っていた分は捨てて作り直す。
    public func resume(_ card: AskCard, turn number: Int, options: LLMCallOptions, onText: @escaping @Sendable (String) -> Void = { _ in }) async throws -> AskOutcome {
        guard var turn = card.turns.first(where: { $0.number == number }) else { throw LLMError(.invalidRequest, "\(number) 番目の問答が無い") }
        turn.answer = ""
        return try await answer(card, turn: turn, group: await sheet.beginGroup(automatic: true), options: options, onText: onText)
    }

    // MARK: 本体

    private static func json(_ q: AskQuestion) -> JSONValue {
        var o: JSONObject = ["text": .string(q.text)]
        o.put("stt", q.stt)
        return .object(o)
    }

    private static func waiting(_ depth: AskDepth) -> JSONValue {
        var a: JSONObject = ["smd": "", "state": "queued"]
        if depth != .normal { a["depth"] = depth == .deep ? "deep" : "book" }
        return .object(a)
    }

    private func answer(
        _ card: AskCard, turn: AskCard.Turn, continuing: Bool = false, group: String, options: LLMCallOptions, onText: @escaping @Sendable (String) -> Void
    ) async throws -> AskOutcome {
        var options = options
        if turn.depth == .wholeBook { options.scope.alwaysConfirm = true }
        let role = turn.depth.role
        let prompt = client.settings.prompts[role] ?? client.settings.prompts["ask"]
        let call = try LLMCall(client, role: role, prompt: prompt?.name, options: options)
        let path = AskCard.path(turn.number) + ".a"
        let writer = AnswerWriter(sheet: sheet, oid: card.oid, path: path, group: group, lap: card.lap, start: continuing ? turn.answer : "", interval: flushInterval, onText: onText)

        var summary = Exchange.Request(target: card.targets.map(\.ref), q: turn.question.text)
        let outcome: AskOutcome
        var stopName = "", end = JSONObject()
        do {
            let material: AskContext
            do { material = try await context.context(target: card.targets, question: turn.question, depth: turn.depth) } catch {
                throw (error as? LLMError) ?? LLMError(.context, "文脈を組み立てられなかった: \(error)")
            }
            summary.ctx = material.ctx
            summary.tiers = material.tiers
            summary.images = material.images.map { "sha256:" + $0.sha256 }
            var set: JSONObject = ["\(path).state": "streaming", "\(path).xid": .string(call.xid), "\(path).smd": .string(continuing ? turn.answer : "")]
            if turn.depth != .normal { set["\(path).depth"] = turn.depth == .deep ? "deep" : "book" }
            if turn.err != nil { set["\(path).err"] = .null }
            try await sheet.append([.objSet(oid: card.oid, set: set)], group: group, lap: card.lap)

            let request = try self.request(card, turn, material, prompt: prompt?.text ?? "", continuing: continuing)
            let stop = try await converse(request, call, limit: turn.depth.toolLimit, writer)
            stopName = stop.reason.name
            if stop.reason == .refusal { throw LLMError(.refusal, "この問いには答えられないと返ってきた") }
            if stop.reason == .contextWindow { throw LLMError(.contextLimit, "送る内容が長すぎる") }
            let text = await writer.text
            if text.isEmpty { throw LLMError(stop.reason == .maxTokens ? .outputLimit : .badResponse, "答えが空だった") }
            end = ["\(path).state": "done", "\(path).model": .string(await call.model), "\(path).stop": .string(stopName)]
            end["props.cites"] = JSONValue(strings: Self.merge(card.cites, Self.cites(in: text)))
            outcome = .done
        } catch let e as BudgetStop {
            stopName = "error:budget"
            end = ["\(path).state": "queued", "\(path).err": "budget"]
            outcome = .stopped(e.excess)
        } catch {
            let e = LLMError(transport: error)
            if stopName.isEmpty || stopName == "end_turn" { stopName = "error:\(e.kind.rawValue)" }
            switch e.kind {
            case .offline, .cancelled:
                end = ["\(path).state": "queued"]
                outcome = .queued
            default:
                // 断られたときの書きかけは、答えとして残さない
                if e.kind == .refusal { await writer.clear() }
                end = ["\(path).state": "error", "\(path).err": .string(e.kind.rawValue)]
                outcome = .failed(e)
            }
        }
        // 取り消された後でも、受け取った分と状態は書く
        let final = end
        try await Task { try await writer.close(final) }.value
        await call.finish(stop: stopName, summary: summary, oid: card.oid.rsString, chars: await writer.text.count, sttFinalMS: turn.question.sttFinalMS)
        return outcome
    }

    private func request(_ card: AskCard, _ turn: AskCard.Turn, _ c: AskContext, prompt: String, continuing: Bool) throws -> LLMRequest {
        let router = client.settings.router, config = try router.config(turn.depth.role), ttl = config.cacheTTL ?? .oneHour
        // 接頭辞の順は、ツール → プロンプト → 本のカード → 章パック（§6.4）
        var system = [LLMSystemText(prompt)]
        if let s = c.card { system.append(LLMSystemText(s, cache: ttl)) }
        if let s = c.pack { system.append(LLMSystemText(s, cache: ttl)) }
        var messages: [LLMMessage] = []
        for t in card.turns where t.number < turn.number && !t.answer.isEmpty {
            messages += [.user(t.question.text), .assistant(t.answer)]
        }
        let detail = String(decoding: try c.detail.serialized(), as: UTF8.self)
        messages.append(LLMMessage(.user, c.images.map(LLMContent.image) + [.text(detail), .text(turn.question.text)]))
        if continuing {
            messages += [.assistant(turn.answer), .user("途中で切れている。切れた所のすぐ後から、続きだけを書く。前の文は繰り返さない。")]
        }
        let available = Dictionary(context.tools.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var r = LLMRequest(config, tools: config.tools.compactMap { available[$0] }, system: system, messages: messages)
        // 全体の effort を変えるとキャッシュが無効になるので、深い問いの分は最後のターンにだけ効かせる
        if let base = try? router.config("ask"), base.model == r.model, base.effort != r.effort, let effort = r.effort {
            r.turnEffort = effort
            r.effort = base.effort
        }
        return r
    }

    /// ツールの往復。上限に達したら、手元の情報で答えるように返す。
    private func converse(_ request: LLMRequest, _ call: LLMCall, limit: Int, _ writer: AnswerWriter) async throws -> LLMStop {
        var r = request, used = 0
        // 上限を伝えた後も呼び続けることがあるので、往復の数そのものにも上限を置く
        for _ in 0..<(limit + 2) {
            await writer.beginTurn()
            let stop = try await call.send(r) { event in
                switch event {
                case .textDelta(let s): await writer.add(s)
                case .restarted: await writer.restartTurn()
                default: break
                }
            }
            guard stop.reason == .toolUse, !stop.toolUses.isEmpty else { return stop }
            r.messages.append(LLMMessage(.assistant, stop.content))
            var results: [LLMContent] = []
            for use in stop.toolUses {
                used += 1
                results.append(await run(use, isOver: used > limit))
            }
            r.messages.append(LLMMessage(.user, results))  // 1 ターンの結果は、1 つの user にまとめて返す
        }
        throw LLMError(.badResponse, "ツールの呼び出しが終わらない")
    }

    private func run(_ use: LLMToolUse, isOver: Bool) async -> LLMContent {
        func fail(_ text: String) -> LLMContent { .toolResult(id: use.id, content: [.text(text)], isError: true) }
        if isOver { return fail("ツールの回数の上限に達した。ここまでの情報で答える。") }
        guard let input = use.input else {
            let v: JSONValue = ["INVALID_JSON": .string(use.rawInput)]
            return fail((try? String(decoding: v.serialized(), as: UTF8.self)) ?? "引数が読めない")
        }
        guard let tool = context.tools.first(where: { $0.name == use.name }) else { return fail("ツール \(use.name) は無い。") }
        let missing = (tool.schema["required"]?.arrayValue ?? []).compactMap(\.stringValue).filter { input[$0] == nil }
        guard missing.isEmpty else { return fail("引数 \(missing.joined(separator: "、")) が無い。") }
        do { return .toolResult(id: use.id, content: try await context.runTool(use.name, input), isError: false) } catch {
            return fail("実行できなかった: \(error)")
        }
    }

    /// 本文の `[^kocr://…]` を、出てきた順に 1 つずつ。
    static func cites(in text: String) -> [String] {
        var out: [String] = [], rest = text[...]
        while let open = rest.range(of: "[^kocr://") {
            let start = rest.index(open.lowerBound, offsetBy: 2)
            guard let close = rest[start...].firstIndex(of: "]") else { break }
            out = merge(out, [String(rest[start..<close])])
            rest = rest[close...]
        }
        return out
    }
    private static func merge(_ a: [String], _ b: [String]) -> [String] { b.reduce(into: a) { if !$0.contains($1) { $0.append($1) } } }
}

/// 受け取った本文をためて、一定の間隔でシートに書く。
private actor AnswerWriter {
    private let sheet: any AskSheet
    private let oid: UUID
    private let path: String
    private let group: String
    private let lap: Int?
    private let interval: Double
    private let onText: @Sendable (String) -> Void
    private(set) var text: String
    /// 今の往復が始まったときの本文。やり直すときは、ここまで戻す
    private var turnStart: String
    private var turn = 0
    private var written: String
    private var timer: Task<Void, Never>?
    private var isFlushing = false
    private var isClosed = false

    init(sheet: any AskSheet, oid: UUID, path: String, group: String, lap: Int?, start: String, interval: Double, onText: @escaping @Sendable (String) -> Void) {
        self.sheet = sheet; self.oid = oid; self.path = path; self.group = group; self.lap = lap; self.interval = interval; self.onText = onText
        text = start; turnStart = start; written = start
    }

    func beginTurn() {
        turn += 1
        turnStart = text
    }

    func add(_ s: String) {
        // ツールの前に書いた文は残し、続きは改行して足す
        if turn > 1, text == turnStart, !text.isEmpty { text += "\n" }
        text += s
        onText(text)
        schedule()
    }

    func restartTurn() {
        text = turnStart
        onText(text)
        schedule()
    }

    func clear() { text = "" }

    private func schedule() {
        guard timer == nil, !isClosed, text != written else { return }
        timer = Task { [interval] in
            try? await Task.sleep(for: .seconds(interval))
            await self.flush()
        }
    }

    private func flush() async {
        if !isClosed, text != written {
            isFlushing = true
            let now = text
            // 書けなくても、最後の書き込みでまとめて書く
            if (try? await sheet.append([.objSet(oid: oid, set: ["\(path).smd": .string(now)])], group: group, lap: lap)) != nil { written = now }
            isFlushing = false
        }
        timer = nil
        schedule()
    }

    /// 残りの本文と、終わりの状態を書く。書きかけの op があれば、その後に書く。
    func close(_ end: JSONObject) async throws {
        isClosed = true
        if isFlushing { await timer?.value } else { timer?.cancel() }
        var set = end
        if text != written { set["\(path).smd"] = .string(text) }
        try await sheet.append([.objSet(oid: oid, set: set)], group: group, lap: lap)
    }
}
