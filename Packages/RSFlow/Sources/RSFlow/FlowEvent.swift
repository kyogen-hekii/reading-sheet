import Foundation
import RSFormat

/// ツールが流す事象（§15.4.4）。
public struct FlowEvent: Equatable, Sendable {
    public var name: String
    public var args: JSONObject
    /// `per_event` で数えるときの単位。同じ出来事には、同じ ID を付ける。
    public var id: String

    /// この事象を引き起こした実例（操作の結果として起きたとき）
    var cause: FlowInstanceID?
    /// 事象が事象を呼んだ深さ
    var depth = 0
    /// `step.ended` は、そのステップのいた実行にだけ届ける（sid はパターンの中でしか一意でない）。
    var run: String?
    /// 届ける先のステップ。nil ならすべて（起動時の出し直しで使う）
    var only: Set<String>?

    /// - Parameter id: 省くと、引数の中の固有の ID（ジョブ・提案・型・拾いなど）を使い、無ければその場で作る。
    public init(_ name: String, _ args: JSONObject = [:], id: String? = nil) {
        self.name = name
        self.args = args
        let natural: String? = switch name {
        case "job.preview.ready", "edition.adopted": args["job"]?.stringValue ?? args["eid"]?.stringValue
        case "proposal.created": args["proposal_id"]?.stringValue
        case "pattern.nominated": args["pattern_id"]?.stringValue
        case "pick.added", "ask.done": args["oid"]?.stringValue
        case "book.delivered": args["book_id"]?.stringValue
        case "lap.started", "lap.ended": args["lap"]?.intValue.map { "lap\($0)" }
        default: nil
        }
        self.id = id ?? natural ?? "ev-" + RSID.random(8)
    }

    /// ステップが終わりの状態になった。始めた事象の引数をそのまま引き継ぐ。
    ///
    /// ID には前のステップの単位を使う。続きも同じ単位で数えられ、ステップどうしが輪になっても必ず止まる。
    static func ended(_ instance: FlowInstance, depth: Int) -> FlowEvent {
        var args = instance.start.args
        args["sid"] = .string(instance.id.sid)
        args["key"] = .string(instance.id.key)
        args["state"] = .string(instance.state.rawValue)
        args["result"] = instance.result.map(JSONValue.object) ?? .null
        var event = FlowEvent("step.ended", args, id: instance.id.key)
        event.run = instance.id.run
        event.depth = depth
        return event
    }
}

/// 条件の変数（§15.4.4）に使う、今の状態。ツールの側が用意する。
public struct FlowFacts: Equatable, Sendable {
    public struct Region: Equatable, Sendable {
        /// `material` / `first` / `revised`
        public var phase: String
        /// 採用中の版の後に増えた材料の数
        public var materialSinceEdition: Int
        /// 採用中の版
        public var edition: String?
        public init(phase: String = "material", materialSinceEdition: Int = 0, edition: String? = nil) {
            self.phase = phase; self.materialSinceEdition = materialSinceEdition; self.edition = edition
        }
    }
    public struct Thread: Equatable, Sendable {
        public var turns: Int
        public var targets: Int
        public init(turns: Int, targets: Int) { self.turns = turns; self.targets = targets }
    }
    /// 今の周回。始まる前は 0
    public var lap = 0
    public var lapKind: String?
    /// この周回で聞き終えた章の数。`chapter.play.ended` を流すときには、その章も数え終えていること
    public var chaptersListened = 0
    public var chaptersTotal = 0
    public var regions: [String: Region] = [:]
    /// `draft` / `first_complete` / `growing`
    public var sheetPhase = "draft"
    public var threads: [String: Thread] = [:]
    public var isOnline = true
    /// 今日の残りの予算（USD）。上限が無ければ nil
    public var budgetDayLeft: Double?
    /// 端末の暦の日付（yyyy-mm-dd）
    public var today: String

    public init(today: String) { self.today = today }

    func variables(rid: String?, thread: String?, isPatched: Bool) -> [String: JSONValue] {
        let region = rid.flatMap { regions[$0] }, talk = thread.flatMap { threads[$0] }
        func number(_ value: Int?) -> JSONValue { value.map { JSONValue($0) } ?? JSONValue.null }
        func text(_ value: String?) -> JSONValue { value.map(JSONValue.string) ?? JSONValue.null }
        return [
            "lap.n": JSONValue(lap), "lap.kind": text(lapKind),
            "chapters.listened": JSONValue(chaptersListened), "chapters.total": JSONValue(chaptersTotal),
            "region.phase": text(region?.phase), "region.material_since_edition": number(region?.materialSinceEdition),
            "sheet.phase": .string(sheetPhase), "thread.turns": number(talk?.turns), "thread.targets": number(talk?.targets),
            "online": .bool(isOnline), "budget.day_left": budgetDayLeft.map(JSONValue.double) ?? JSONValue.null,
            "run.patched": .bool(isPatched), "today": .string(today),
        ]
    }
}

/// 判定の結果 1 つ。
public struct StepDecision: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// 操作を順に呼ぶ
        case perform
        /// チップかカードを出す
        case offer
        /// ユーザーのステップが始まった
        case begin
        /// 終わりの状態になった
        case end
    }
    public var kind: Kind
    public var record: FlowStepRecord
    public var id: FlowInstanceID { record.id }
}

/// 出ているチップ（`confirm: chip`）か、はい／いいえのカード（`ask`）。
public struct FlowOffer: Equatable, Sendable, Identifiable {
    public var id: FlowInstanceID
    public var slot: FlowSlot
    public var title: String
    public var text: String
    /// `lap_mark` / `region_header` / `player` / `toast`
    public var place: String
    /// 見出し帯に出すときのリージョン
    public var region: String?
    public var isQuestion: Bool
    /// 失敗したものの再試行か
    public var isRetry: Bool
    /// LLM を使う。見込み額を添える
    public var isCostly: Bool
    /// 選択肢の文言
    public var options: [String]
    public var actions: [FlowStep.Action]
    public var offeredAt: Stamp
    /// 押すと次の周回に進み、今の周回のほかのチップが片付くか
    public var advancesLap: Bool { actions.contains { $0.name == "lap.start" } }
}
