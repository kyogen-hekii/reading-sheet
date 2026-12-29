import Foundation
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// 1 つの問いの進行（§5.6、§6.6）。カードを作り、答えを流し込み、固定する。全部で 1 つの undo グループになる。
@MainActor public final class AskCoordinator {
    private let session: any SheetSession
    public var service: any AskService
    /// 画面の状態機械への知らせ。どのカードのことかを添える
    public var onEvent: @MainActor (ScreenEvent, UUID) -> Void = { _, _ in }
    /// 流れ込んでいる途中の答え（まだ op にしていない分も含む）。画面はこれを重ねて描く
    public private(set) var streaming: [UUID: String] = [:]
    public var onStream: @MainActor (UUID) -> Void = { _ in }
    /// 答えの途中を op にする間隔（§6.6 の 2）
    var persistEvery = Duration.seconds(1)

    private struct Running { var request: AskRequest; var group: String; var task: Task<Void, Never>?; var isOffline = false }
    private var running: [UUID: Running] = [:]

    public init(session: any SheetSession, service: any AskService = OfflineAskService()) { self.session = session; self.service = service }

    /// 確定した問いの文から始める。カードは、送信を待たずにすぐ出す（P12b）。
    @discardableResult
    public func begin(_ request: AskRequest, card bodies: [OpBody]) -> [Op] {
        let group = session.beginGroup()
        running[request.card] = Running(request: request, group: group)
        let ops = session.append(bodies, ink: [], group: .named(group))
        send(request.card, confirmed: false)
        return ops
    }

    /// 「送る」。失敗・送信待ち・予算の確認の後に、もう一度送る。
    public func resend(_ card: UUID, confirmed: Bool) {
        guard running[card] != nil else { return }
        onEvent(.askSend, card)
        send(card, confirmed: confirmed)
    }

    /// つながった。通信できずに待っていた問いを、順に送り直す（予算の確認で止まっているものは送らない）。
    public func resendOffline() {
        for card in running.filter({ $0.value.isOffline }).keys.sorted(by: { $0.uuidString < $1.uuidString }) { resend(card, confirmed: false) }
    }

    /// 「やめる」。カードと、そこまでの答えは残す。
    public func cancel(_ card: UUID) {
        running[card]?.task?.cancel()
        if let text = streaming.removeValue(forKey: card) { put(card, ["props.a.smd": .string(text)]) }
        if session.state.object(card)?.text("a.state") == "streaming" { put(card, ["props.a.state": "error"]) }
        running[card] = nil
        onEvent(.askDismissed, card)
    }

    /// シートを閉じる前に、進んでいる問いを全部止める。受け取った分と問いは残り、後で「送る」で続けられる。
    public func stop() {
        for (card, run) in running where run.task != nil {
            run.task?.cancel()
            put(card, ["props.a.smd": .string(streaming[card] ?? ""), "props.a.state": "queued"])
        }
        running = [:]; streaming = [:]
    }

    /// もう一度問う（↻、または起動し直した後の「送る」）。同じカードに、新しい答えを入れる。
    public func restart(_ request: AskRequest) {
        guard session.state.isObjectAlive(request.card) else { return }
        running[request.card]?.task?.cancel()
        streaming[request.card] = nil
        begin(request, card: [.objSet(oid: request.card, set: ["props.a.state": "streaming", "props.a.smd": ""])])
    }

    /// 送信待ち・失敗・予算の確認で止まっていて、「送る」で続けられるか（起動し直した後は、続けられない）。
    public func isWaiting(_ card: UUID) -> Bool { running[card].map { $0.task == nil } ?? false }
    public func isRunning(_ card: UUID) -> Bool { running[card]?.task != nil }

    private func put(_ card: UUID, _ set: JSONObject) {
        guard let group = running[card]?.group, session.state.isObjectAlive(card) else { return }
        session.append([.objSet(oid: card, set: set)], ink: [], group: .named(group))
    }

    private func send(_ card: UUID, confirmed: Bool) {
        guard let run = running[card] else { return }
        run.task?.cancel()
        running[card]?.isOffline = false
        let events = service.ask(run.request, state: session.state, confirmed: confirmed)
        running[card]?.task = Task { [weak self] in
            var text = "", saved = "", last = ContinuousClock.now
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                // 問いごと undo されたら、残りは捨てる（費用の記録は RSLLM が残す）。
                guard self.session.state.isObjectAlive(card) else { self.streaming[card] = nil; self.running[card] = nil; self.onEvent(.askDismissed, card); return }
                switch event {
                case .delta, .text:
                    if text.isEmpty { self.put(card, ["props.a.state": "streaming"]); self.onEvent(.firstToken, card) }
                    switch event { case .delta(let piece): text += piece; case .text(let whole): text = whole; default: break }
                    self.streaming[card] = text
                    self.onStream(card)
                    if ContinuousClock.now - last >= self.persistEvery {
                        self.put(card, ["props.a.smd": .string(text)]); saved = text; last = .now
                    }
                case .done(let cites, let model, let xid, let cost):
                    self.streaming[card] = nil
                    if let group = self.running[card]?.group {
                        self.session.append([AskCard.finish(card, smd: text, cites: cites, model: model, xid: xid, costUSD: cost)], ink: [], group: .named(group))
                    }
                    self.running[card] = nil
                    self.onEvent(.askDone, card)
                    return
                case .needsConfirm(let usd):
                    self.put(card, ["props.a.state": "queued"]); self.running[card]?.task = nil; self.onEvent(.askNeedsConfirm(usd), card); return
                case .queued:
                    self.put(card, ["props.a.state": "queued"]); self.running[card]?.task = nil; self.running[card]?.isOffline = true; self.onEvent(.askQueued, card); return
                case .failed(let why):
                    self.streaming[card] = nil
                    self.put(card, text == saved ? ["props.a.state": "error"] : ["props.a.smd": .string(text), "props.a.state": "error"])
                    self.running[card]?.task = nil
                    self.onEvent(.askFailed(why), card)
                    return
                }
            }
            // 知らせの無いまま終わった
            guard let self, !Task.isCancelled else { return }
            self.streaming[card] = nil
            self.put(card, ["props.a.smd": .string(text), "props.a.state": "error"])
            self.running[card]?.task = nil
            self.onEvent(.askFailed("答えが途中で切れました"), card)
        }
    }
}

/// 問いの対象の決め方（§5.6）: 明示したもの → 60 秒以内に貼った・拾ったもの → 再生中の図 → 今のリージョン。
public struct AskTargeting: Sendable {
    public struct Recent: Equatable, Sendable {
        public var target: AskCard.Target
        public var at: Date
        public init(target: AskCard.Target, at: Date) { self.target = target; self.at = at }
    }
    public var recent: Recent?
    public static let window = 60.0
    public init() {}

    public func decide(explicit: AskCard.Target?, playing: AskCard.Target?, current rid: String, now: Date = Date()) -> AskCard.Target {
        if let explicit { return explicit }
        if let recent, now.timeIntervalSince(recent.at) <= Self.window { return recent.target }
        return playing ?? .region(rid: rid)
    }
}
