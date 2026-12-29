import Foundation
import RSFlow
import RSFormat
import RSObjectsCore

/// 問答のスレッド（§15.3.3）。続きの問いか、同じ対象への 120 秒以内の問いは、同じスレッドにまとめる。
public struct AskThreads: Sendable {
    public static let joins = 120.0
    private var thread: String?
    private var target: AskCard.Target?
    private var lastAt = Date.distantPast
    private var isOpen = false
    public init() {}

    /// 次の問いのスレッド。
    /// - Parameter following: 続きを聞くカードのスレッド
    /// - Returns: `closed` は、これで区切りになった前のスレッド
    public mutating func next(_ target: AskCard.Target, following: String?, now: Date = Date(), make: () -> String = { "th-" + RSID.random(8) }) -> (id: String, closed: String?) {
        let joined = isOpen && target == self.target && now.timeIntervalSince(lastAt) <= Self.joins ? thread : nil
        let id = following ?? joined ?? make()
        let closed = isOpen && thread != id ? thread : nil
        thread = id; self.target = target; lastAt = now; isOpen = true
        return (id, closed)
    }
    /// 答えが終わった。
    public mutating func answered(now: Date = Date()) { lastAt = now }
    /// 区切る（次の章の再生、アプリが裏に回った、「結論を落とす」）。
    public mutating func close() -> String? { defer { isOpen = false }; return isOpen ? thread : nil }
    /// 続きの問いが無いまま `idle` 秒たったら区切る。
    public mutating func idle(_ idle: Double, now: Date = Date()) -> String? { isOpen && now.timeIntervalSince(lastAt) >= idle ? close() : nil }
}

/// シートの変化から、運び方の事象を拾う（§15.4.4）。前に見たときとの差だけを知らせる。
public struct SheetWatch: Sendable {
    private struct Material: Equatable, Sendable { var picks = 0, qas = 0, concls = 0, marks = 0 }
    private var seen: [String: Material]
    private var phase: String

    public init(_ state: SheetState, _ facts: FlowFacts) { seen = Self.count(state); phase = facts.sheetPhase }

    public mutating func update(_ state: SheetState, _ facts: FlowFacts) -> [FlowEvent] {
        let now = Self.count(state)
        var out: [FlowEvent] = []
        for region in state.regions {
            let old = seen[region.rid] ?? Material(), new = now[region.rid] ?? Material()
            // 減ったとき（undo・削除）は、清書の材料が増えたことにはならない。
            if new.picks > old.picks || new.qas > old.qas || new.concls > old.concls {
                out.append(FlowEvent("region.material.changed", ["rid": .string(region.rid), "picks": JSONValue(new.picks), "qas": JSONValue(new.qas), "concls": JSONValue(new.concls)]))
            }
            if new.marks > 0, old.marks == 0 { out.append(FlowEvent("akapen.pending", ["rid": .string(region.rid), "marks": JSONValue(new.marks)])) }
        }
        if facts.sheetPhase == "first_complete", phase == "draft" { out.append(FlowEvent("sheet.first_complete")) }
        seen = now; phase = facts.sheetPhase
        return out
    }

    public static func closed(_ thread: String, _ facts: FlowFacts) -> FlowEvent {
        let t = facts.threads[thread]
        return FlowEvent("thread.closed", ["thread": .string(thread), "turns": JSONValue(t?.turns ?? 0), "targets": JSONValue(t?.targets ?? 0)])
    }

    private static func count(_ state: SheetState) -> [String: Material] {
        var out: [String: Material] = [:]
        for o in state.objects {
            guard let kind = o.objectKind, kind.isFlowing, let rid = state.effectiveAnchor(ofObject: o.oid)?.rid else { continue }
            // 答えの途中のカードは、まだ材料に数えない。
            switch kind {
            case .pick: out[rid, default: .init()].picks += 1
            case .qa: if o.text("a.state") == "done" { out[rid, default: .init()].qas += 1 }
            default: out[rid, default: .init()].concls += 1
            }
        }
        for s in state.strokes where s.tags.contains("akapen") && !s.tags.contains("akapen-done") {
            if let rid = state.effectiveAnchor(ofStroke: s.sid)?.rid { out[rid, default: .init()].marks += 1 }
        }
        return out
    }
}

/// 周回の途中に足せるステップ（§15.6 の「ここにステップを足す」）。
public enum StepAdditions {
    public struct Choice: Identifiable, Sendable {
        public var id: String
        public var title: String
        public var note: String
        var event: String
        var actions: [FlowStep.Action]
        var repeats: FlowStep.Repeat
    }
    /// アプリが行うもの。どれも費用はかからない。
    public static let choices: [Choice] = [
        .init(id: "tray", title: "章末に図トレイを開く", note: "聞き終えた章の図を、パネルに並べます", event: "chapter.play.ended", actions: [.init("tray.show", ["chapter": "$event.chapter_id"])], repeats: .perChapter),
        .init(id: "focus", title: "章末に、その章の終わりへ移る", note: "拾い帯の先頭ではなく、書き終わりの所を出します", event: "chapter.play.ended", actions: [.init("sheet.focus", ["rid": "$event.rid", "at": "end"])], repeats: .perChapter),
        .init(id: "panel", title: "章末にパネルを開く", note: "次の章をすぐ選べます", event: "chapter.play.ended", actions: [.init("panel.set", ["height": "middle"])], repeats: .perChapter),
        .init(id: "continue", title: "章末で止まらずに次の章へ", note: "続けて聞く設定にします", event: "chapter.play.near_end", actions: [.init("player.set", ["after_chapter": "continue"])], repeats: .perEvent),
        .init(id: "notify", title: "章末に知らせる", note: "ロック中でも分かるように通知します", event: "chapter.play.ended", actions: [.init("notify.local", ["text": "章を聞き終わりました"])], repeats: .perChapter),
    ]

    public static func step(_ choice: Choice, sid: String) -> FlowStep { make(sid, choice.title, choice.event, choice.actions, choice.repeats) }
    /// 自分で行うこと。章末に、カードとして出す。
    public static func checklist(_ text: String, sid: String) -> FlowStep {
        make(sid, text, "chapter.play.ended", [.init("checklist.show", ["text": .string(text)])], .perChapter)
    }
    private static func make(_ sid: String, _ title: String, _ event: String, _ actions: [FlowStep.Action], _ repeats: FlowStep.Repeat) -> FlowStep {
        let json: JSONValue = [
            "sid": .string(sid), "title": .string(title), "actor": "app", "on": ["event": .string(event)],
            "do": .array(actions.map { ["action": .string($0.name), "args": .object($0.args)] }),
            "confirm": "auto", "repeat": .string(repeats.rawValue), "origin": ["kind": "practice"],
        ]
        // 上の形は、試験で全部読めることを確かめてある。
        return try! FlowStep(json: json)
    }
}
