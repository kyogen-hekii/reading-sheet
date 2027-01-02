import Foundation
import RSFlow
import RSFormat
import RSObjectsCore

/// 運び方の操作（§15.4.4）を、画面が実行できる形にしたもの。
public enum AppCommand: Equatable, Sendable {
    public enum FocusPoint: String, Sendable { case pickStrip = "pick_strip", header, end }
    case startLap(kind: String)
    case preload(chapter: String)
    case afterChapter(String)
    case prefetch(rid: String)
    case focus(rid: String, at: FocusPoint)
    case showTray(chapter: String)
    case panel(PanelState.Height)
    case armMic
    case notify(String)
    case job(SheetScreen.JobKind, JobScope, batch: Bool)
    case openPreview(job: String)
    case adopt(job: String)
    case digest(lap: Int)
    case checklist(String)
    /// 型・スキルの改訂の提案（§7.8）
    case proposal(id: String)
    /// 「この周回の運び方を残す」の画面
    case offerSave
    /// 音声解説を作る（§5.11）
    case commentary(rid: String)

    /// 語彙にあっても、この端末のこの版では動かせない操作は nil。
    public init?(_ action: String, _ args: JSONObject) {
        func text(_ key: String) -> String? { args[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        switch action {
        case "lap.start": guard let kind = text("kind") else { return nil }; self = .startLap(kind: kind)
        case "player.preload": guard let c = text("chapter") else { return nil }; self = .preload(chapter: c)
        case "player.set": guard let v = text("after_chapter") else { return nil }; self = .afterChapter(v)
        case "sheet.prefetch": guard let r = text("rid") else { return nil }; self = .prefetch(rid: r)
        case "sheet.focus": guard let r = text("rid") else { return nil }; self = .focus(rid: r, at: text("at").flatMap(FocusPoint.init) ?? .header)
        case "tray.show": guard let c = text("chapter") else { return nil }; self = .showTray(chapter: c)
        case "panel.set":
            switch text("height") {
            case "folded", "collapsed", "low", "min": self = .panel(.folded)
            case "middle", "mid", "medium", "half": self = .panel(.middle)
            case "large", "high", "max": self = .panel(.large)
            default: return nil
            }
        case "mic.arm": self = .armMic
        case "notify.local": guard let t = text("text") else { return nil }; self = .notify(t)
        case "typeset.run": guard let s = Self.scope(args["scope"]) else { return nil }; self = .job(.typeset, s, batch: args["batch"]?.boolValue ?? false)
        case "akapen.run": guard let r = text("rid") else { return nil }; self = .job(.akapen, .region(r), batch: false)
        case "typeset.open_preview": guard let j = text("job") else { return nil }; self = .openPreview(job: j)
        case "typeset.adopt": guard let j = text("job") else { return nil }; self = .adopt(job: j)
        case "digest.show": guard let n = args["lap"]?.intValue else { return nil }; self = .digest(lap: n)
        case "checklist.show": guard let t = text("text") else { return nil }; self = .checklist(t)
        case "proposal.show": guard let i = text("id") else { return nil }; self = .proposal(id: i)
        case "flow.offer_save": self = .offerSave
        case "commentary.make": guard let r = text("rid") else { return nil }; self = .commentary(rid: r)
        default: return nil
        }
    }

    static func scope(_ value: JSONValue?) -> JobScope? {
        switch value?["kind"]?.stringValue {
        case "sheet": .sheet
        case "region": value?["rid"]?.stringValue.map(JobScope.region)
        case "section":
            if let rid = value?["rid"]?.stringValue, let sid = value?["sid"]?.stringValue { .section(rid: rid, sid: sid) } else { nil }
        default: nil
        }
    }
}

/// 運び方の実行基盤から見たシート（`FlowSheet`）。
public final class SessionFlowSheet: FlowSheet {
    public let sheetID: String
    public let bookID: String
    public let bookTitle: String
    public let device: String
    private let session: any SheetSession
    private let context: @MainActor @Sendable () -> FactsContext

    /// 状態の外にある材料。
    public struct FactsContext: Sendable {
        public var chapters: [String]
        public var isOnline: Bool
        public var budgetDayLeft: Double?
        public init(chapters: [String] = [], isOnline: Bool = true, budgetDayLeft: Double? = nil) {
            self.chapters = chapters; self.isOnline = isOnline; self.budgetDayLeft = budgetDayLeft
        }
    }

    @MainActor public init(session: any SheetSession, device: String, context: @escaping @MainActor @Sendable () -> FactsContext) {
        self.session = session; self.device = device; self.context = context
        sheetID = session.manifest.sheetID.rsString; bookID = session.manifest.bookID; bookTitle = session.manifest.title
    }

    public func flowOps() async -> [Op] { await session.state.flowOps }
    public func append(_ drafts: [FlowDraft]) async throws -> [Op] { await session.append(automatic: drafts.map { ($0.body, $0.lap) }) }
    public func facts() async -> FlowFacts {
        await MainActor.run { SheetFacts.make(session.state, context(), today: Timestamp.localDay(Date())) }
    }
}

/// シートの状態から、運び方の条件に使う値を作る。
public enum SheetFacts {
    /// 聞き終えた章の印の置き場所（`sheet.set`）。周回ごとに持つ。
    public static func heard(_ chapter: String, lap: Int) -> OpBody { .sheetSet(path: "heard.\(lap).\(chapter)", value: true) }
    public static func heardChapters(_ state: SheetState, lap: Int) -> Set<String> {
        var out: Set<String> = []
        if let object = state.fields["heard"]?[String(lap)]?.objectValue { for m in object.members where m.value.boolValue == true { out.insert(m.key) } }
        let prefix = "heard.\(lap)."
        for m in state.fields.members where m.key.hasPrefix(prefix) && m.value.boolValue == true { out.insert(String(m.key.dropFirst(prefix.count))) }
        return out
    }

    public static func make(_ state: SheetState, _ context: SessionFlowSheet.FactsContext, today: String) -> FlowFacts {
        var facts = FlowFacts(today: today)
        let chapters = context.chapters.isEmpty ? state.regions.compactMap(\.chapterID) : context.chapters
        facts.lap = state.currentLap?.number ?? 0
        facts.lapKind = state.currentLap?.kind
        facts.chaptersTotal = chapters.count
        // 周回の始まる前に聞いた章は、これから始まる 1 周目の分とする。
        facts.chaptersListened = heardChapters(state, lap: max(1, facts.lap)).intersection(chapters).count
        facts.isOnline = context.isOnline
        facts.budgetDayLeft = context.budgetDayLeft

        var adopted: [String: HLCTime] = [:]
        // 原文の初版は読むための土台で、LLM の清書ではない。運び方の「版ができた」には数えない。
        for version in state.regions {
            if let eid = version.currentEdition, !EditionMeta.isOriginalID(eid) { adopted[version.rid] = editionTime(eid) }
        }
        for region in state.regions where region.kind == "chapter" {
            let edition = region.currentEdition.flatMap { EditionMeta.isOriginalID($0) ? nil : $0 }
            facts.regions[region.rid] = .init(phase: edition == nil ? "material" : "first", materialSinceEdition: 0, edition: edition)
        }
        for object in state.objects {
            guard let rid = state.effectiveAnchor(ofObject: object.oid)?.rid else { continue }
            if object.objectKind == .qa {
                let thread = object.text("thread")
                if !thread.isEmpty {
                    let targets = object.prop("targets")?.arrayValue?.count ?? 0, old = facts.threads[thread]
                    facts.threads[thread] = .init(turns: (old?.turns ?? 0) + 1, targets: max(old?.targets ?? 0, targets))
                }
            }
            guard object.objectKind == .pick || object.objectKind == .qa || object.objectKind == .concl, facts.regions[rid] != nil else { continue }
            guard let since = adopted[rid] else { if facts.regions[rid]?.edition == nil { facts.regions[rid]?.materialSinceEdition += 1 }; continue }
            if object.createdAt > since { facts.regions[rid]?.materialSinceEdition += 1 }
        }
        let all = facts.regions.values, made = all.filter { $0.edition != nil }.count
        facts.sheetPhase = made == 0 || made < all.count ? "draft" : "first_complete"
        return facts
    }

    /// 版を採用した時刻の代わりに、版の ID の時刻（`e-20270102-101530-…`）を使う。
    /// 採用の時刻は `SheetState` から引けない（要判断として NOTES に書いた）。
    static func editionTime(_ eid: String) -> HLCTime? {
        let parts = eid.split(separator: "-")
        guard parts.count >= 3, parts[1].count == 8, parts[2].count == 6, let day = Int(parts[1]), let time = Int(parts[2]) else { return nil }
        var c = DateComponents()
        c.year = day / 10000; c.month = day / 100 % 100; c.day = day % 100
        c.hour = time / 10000; c.minute = time / 100 % 100; c.second = time % 100
        guard let date = Calendar(identifier: .gregorian).date(from: c) else { return nil }
        return HLCTime(wallMS: Int64(date.timeIntervalSince1970 * 1000), counter: 0, device: "")
    }
}

/// ツールの側の出来事を、運び方の事象（§15.4.4）にする。
public enum FlowEvents {
    public enum ChapterMoment: String, Sendable { case started, nearEnd = "near_end", ended }

    /// 章の再生の事象。章の並びは、本の目次（無ければシートのリージョン）から決める。
    public static func chapter(_ moment: ChapterMoment, _ id: String, chapters: [String], state: SheetState) -> FlowEvent {
        let all = chapters.isEmpty ? state.regions.compactMap(\.chapterID) : chapters
        let n = all.firstIndex(of: id) ?? 0, next = all.indices.contains(n + 1) && !all.isEmpty ? all[n + 1] : nil
        func text(_ s: String?) -> JSONValue { s.map(JSONValue.string) ?? .null }
        return FlowEvent("chapter.play." + moment.rawValue, [
            "chapter_id": .string(id), "rid": .string(RSID.region(chapterID: id)), "index": JSONValue(n + 1), "is_last": .bool(next == nil),
            "next_chapter_id": text(next), "next_rid": text(next.map { RSID.region(chapterID: $0) }),
        ])
    }
    public static func entered(_ rid: String, from old: String?, state: SheetState) -> FlowEvent {
        let all = state.regions.filter { !$0.isHidden }.map(\.rid)
        return FlowEvent("region.entered", ["rid": .string(rid), "index": JSONValue((all.firstIndex(of: rid) ?? 0) + 1),
                                            "from_index": old.flatMap { all.firstIndex(of: $0) }.map { JSONValue($0 + 1) } ?? .null])
    }
    public static func picked(_ oid: UUID, _ draft: PickDraft) -> FlowEvent {
        FlowEvent("pick.added", ["oid": .string(oid.rsString), "rid": .string(draft.rid), "pk": .string(draft.kind.rawValue)])
    }
    public static func answered(_ card: UUID, state: SheetState) -> FlowEvent? {
        guard let o = state.object(card), let rid = state.effectiveAnchor(ofObject: card)?.rid else { return nil }
        return FlowEvent("ask.done", ["oid": .string(card.rsString), "rid": .string(rid), "thread": .string(o.text("thread"))])
    }
    public static func edition(_ name: String, _ meta: EditionMeta, job: String, reason: String? = nil) -> FlowEvent {
        FlowEvent(name, ["job": .string(job), "rid": .string(meta.rid), "eid": .string(meta.eid), "first": .bool(meta.parent == nil), "reason": .string(reason ?? meta.reason.rawValue)])
    }
    public static func opened(_ sheetID: UUID) -> FlowEvent { FlowEvent("sheet.opened", ["sheet_id": .string(sheetID.rsString)]) }
    public static let foreground = FlowEvent("app.foreground"), background = FlowEvent("app.background")
}

/// 畳んだパネルの左端に出す、周回の印（「1周 5/12」。§15.6）。
public enum LapBadge {
    public static func text(_ facts: FlowFacts, offers: Int) -> String {
        let base = facts.lap > 0 ? "\(facts.lap)周 \(facts.chaptersListened)/\(facts.chaptersTotal)" : "\(facts.chaptersListened)/\(facts.chaptersTotal)"
        return offers > 0 ? base + " ・\(offers)" : base
    }
}
