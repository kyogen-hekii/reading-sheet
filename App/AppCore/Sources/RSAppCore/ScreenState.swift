import Foundation
import RSCanvasCore

/// 清書などのジョブの範囲（§15.4.4 の `scope`）。
public enum JobScope: Equatable, Sendable {
    case sheet
    case region(String)
    case section(rid: String, sid: String)
}

/// 画面B（シート）の状態（§5.3）。
public enum SheetScreen: Equatable, Sendable {
    public enum Ask: Equatable, Sendable { case recording, sending, streaming, queued, error(String), confirm(costUSD: Double) }
    public enum JobKind: String, Sendable { case typeset, akapen, pattern }
    public enum Job: Equatable, Sendable { case preparing, confirm(costUSD: Double), running(Double), preview, error(String) }

    case write
    case select
    case ask(Ask)
    case job(JobKind, JobScope, Job)
    case akapen
    case overview
    case focus(rid: String, sid: String)
    case nominate
    case flow

    /// ユーザーの手を借りずに、何かが進んでいるか、答えを待っているか。
    private var isWaiting: Bool {
        switch self {
        case .ask(let a): a != .recording
        case .job(_, _, .running): true
        default: false
        }
    }
    /// Pencil で書けるか。待ち時間のある状態でも、書く手は止めない。
    public var allowsInk: Bool {
        switch self {
        case .write, .akapen, .select, .overview: true
        case .ask(.recording): false  // 録音中の Pencil は指さし（§5.6）
        case .ask: true
        case .job(_, _, .preview), .focus, .nominate, .flow: false
        case .job: true
        }
    }
}

/// 画面B に届く出来事。
public enum ScreenEvent: Equatable, Sendable {
    case selected, selectionCleared
    case mic, micCancelled, transcriptReady, transcriptEmpty
    case firstToken, askDone, askFailed(String), askQueued, askNeedsConfirm(Double), askSend, askDismissed
    case job(SheetScreen.JobKind, JobScope), jobRun, jobNeedsConfirm(Double), jobProgress(Double), jobReady, jobFailed(String), jobAdopted, jobClosed
    case tool(ToolState.Mode)
    /// ズームの変化（意味ズームに入っているか）
    case zoom(isOverview: Bool)
    case openFocus(rid: String, sid: String), openNominate, openFlow, closed
}

extension SheetScreen {
    /// 次の状態。表に無い組み合わせでは変わらない。
    public func next(_ event: ScreenEvent) -> SheetScreen {
        // 答えを待っている間も、清書が走っている間も、書く・選ぶ・次の問いは止めない。待っていた仕事は裏で続き、終わったら知らせる。
        if isWaiting {
            switch event {
            case .selected, .job, .tool(.akapen), .zoom(isOverview: true), .openFocus, .openFlow, .mic: return SheetScreen.write.next(event)
            default: break
            }
        }
        return switch (self, event) {
        // 選ぶ
        case (.write, .selected), (.overview, .selected), (.akapen, .selected): .select
        case (.select, .selectionCleared): .write
        case (.select, .openNominate): .nominate
        case (.nominate, .closed): .select

        // 問う
        case (.write, .mic), (.select, .mic), (.overview, .mic), (.akapen, .mic), (.focus, .mic): .ask(.recording)
        case (.ask(.recording), .mic), (.ask(.recording), .transcriptReady): .ask(.sending)
        case (.ask(.recording), .micCancelled), (.ask(.recording), .transcriptEmpty), (.ask(.sending), .transcriptEmpty): .write
        case (.ask(.sending), .firstToken): .ask(.streaming)
        case (.ask(.sending), .askQueued), (.ask(.streaming), .askQueued): .ask(.queued)
        case (.ask(.sending), .askNeedsConfirm(let usd)): .ask(.confirm(costUSD: usd))
        case (.ask(.sending), .askFailed(let why)), (.ask(.streaming), .askFailed(let why)): .ask(.error(why))
        case (.ask(.streaming), .askDone), (.ask(.sending), .askDone): .write
        // 前に送れなかったカードの「送る」は、書いている間や選んでいる間にも押せる
        case (.ask(.queued), .askSend), (.ask(.error), .askSend), (.ask(.confirm), .askSend), (.write, .askSend), (.select, .askSend), (.overview, .askSend): .ask(.sending)
        case (.ask(let a), .askDismissed) where a != .recording: .write

        // 清書・赤ペン・型
        case (.write, .job(let k, let s)), (.select, .job(let k, let s)), (.akapen, .job(let k, let s)), (.overview, .job(let k, let s)): .job(k, s, .preparing)
        case (.job(let k, let s, .preparing), .jobRun), (.job(let k, let s, .confirm), .jobRun), (.job(let k, let s, .error), .jobRun): .job(k, s, .running(0))
        case (.job(let k, let s, .preparing), .jobNeedsConfirm(let usd)): .job(k, s, .confirm(costUSD: usd))
        case (.job(let k, let s, .running), .jobProgress(let p)): .job(k, s, .running(p))
        case (.job(let k, let s, .running), .jobReady): .job(k, s, .preview)
        case (.job(let k, let s, .running), .jobFailed(let why)), (.job(let k, let s, .preview), .jobFailed(let why)): .job(k, s, .error(why))
        case (.job(_, _, .preview), .jobAdopted), (.job, .jobClosed): .write

        // 赤ペン
        case (.write, .tool(.akapen)), (.select, .tool(.akapen)): .akapen
        case (.akapen, .tool(let m)) where m != .akapen: .write
        // 道具を持ち替えたら、選択は外れる
        case (.select, .tool(let m)) where m != .lasso: .write

        // 全体
        case (.write, .zoom(isOverview: true)): .overview
        case (.overview, .zoom(isOverview: false)): .write

        // 読む幅、運び方
        case (.write, .openFocus(let rid, let sid)), (.select, .openFocus(let rid, let sid)), (.overview, .openFocus(let rid, let sid)): .focus(rid: rid, sid: sid)
        case (.write, .openFlow), (.overview, .openFlow), (.select, .openFlow): .flow
        case (.focus, .closed), (.flow, .closed): .write
        default: self
        }
    }
}

/// パネル（画面C）。
public struct PanelState: Equatable, Sendable {
    public enum Height: String, Sendable, CaseIterable { case folded, middle, large }
    public enum Tab: String, Sendable, CaseIterable {
        case listen, figures, text, contents, picks, patterns
        public var title: String {
            switch self {
            case .listen: "聞く"; case .figures: "図"; case .text: "本文"; case .contents: "目次"; case .picks: "拾い"; case .patterns: "型"
            }
        }
    }
    public var height = Height.folded
    public var tab = Tab.listen
    public init() {}

    /// 取っ手を動かした先。
    public func height(draggedBy dy: Double, velocity: Double) -> Height {
        let all = Height.allCases, i = all.firstIndex(of: height)!
        let step = velocity.magnitude > 500 || dy.magnitude > 60 ? (dy + velocity * 0.1 < 0 ? 1 : -1) : 0
        return all[min(all.count - 1, max(0, i + step))]
    }
}

/// 画面の予算と寸法（§5.1.1、§5.1.2）。
public enum Chrome {
    public static let barHeight = 40.0
    public static let handleHeight = 36.0
    public static let micSize = 48.0
    public static let hitSize = 44.0
    /// 横持ちのときのパネルの幅
    public static let sidePanelWidth = 320.0
    /// これより広ければ、パネルを横に並べて固定できる（設定）
    public static let dockWidth = 1000.0

    /// 開いたパネルの高さ。
    public static func panelHeight(_ h: PanelState.Height, viewHeight: Double) -> Double {
        switch h { case .folded: handleHeight; case .middle: viewHeight * 0.45; case .large: viewHeight * 0.88 }
    }
    /// 常に出ている UI の、画面に占める割合（P28: 書いている間は 5% 以下、上のバーを出して 8.5% 以下）。
    public static func share(width: Double, height: Double, showsBar: Bool) -> Double {
        let mic = Double.pi * micSize * micSize / 4
        return (MinimapModel.width * height + handleHeight * width + mic + (showsBar ? barHeight * width : 0)) / (width * height)
    }

    /// 触っている点がパネルに隠れないための、上向きのずらし幅（§5.1.2）。
    public static func lift(pointY: Double, panelTop: Double, margin: Double = 80) -> Double { max(0, pointY + margin - panelTop) }
}

/// 上のバーの出し入れ（§5.1.2）: 2 本目のストロークから隠し、上端か空白のタップで戻す。
public struct BarVisibility: Equatable, Sendable {
    public private(set) var isVisible = true
    private var strokes = 0
    public init() {}
    public mutating func strokeEnded() { strokes += 1; if strokes >= 2 { isVisible = false } }
    public mutating func scrolled() { isVisible = false }
    public mutating func tapped(atTop: Bool) { isVisible = atTop ? true : !isVisible; strokes = 0 }
}
