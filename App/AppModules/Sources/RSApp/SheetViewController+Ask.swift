import RSAppCore
import RSCanvasCore
import RSFormat
import RSObjectsCore
import RSSpeech
import RSSpeechCore
import UIKit

/// 作っている途中の問い。
struct AskDraft {
    /// 選んだもの・囲んだもの・指さしたもの
    var target: AskCard.Target?
    /// 録音中に打った印。最初の印が対象になる
    var marks: [AskRequest.Mark] = []
    var options: AskRequest.Options = []
    /// 続きを聞くカードのスレッド
    var following: String?
    /// 録音中に指したもの（指した順）
    var pointed: [AskCard.Target] = []
    /// 選んだ手書きの絵
    var picture: Data?
    /// 話した言葉を、問いにせず、テキストとして置く所。nil なら問い
    var writesAt: Point2D?
}

/// 問う（§5.6）。
extension SheetViewController {
    func connectAsking() {
        mic.onTap = { [weak self] in self?.micTapped() }
        mic.onHold = { [weak self] in
            guard let self, !self.isRecording else { return }
            self.showMenu([
                Command("声で書く", "mic.badge.plus") { [weak self] in self?.writeByVoice() },
                Command("深く問う", "brain") { [weak self] in self?.beginAsking(options: .deep) },
                Command("本全体で問う", "books.vertical") { [weak self] in self?.beginAsking(options: .wholeBook) },
                Command("画像なしで問う", "photo.badge.minus") { [weak self] in self?.beginAsking(options: .withoutImages) },
                Command("文字で問う", "keyboard") { [weak self] in self?.askByText(nil) },
            ], at: self.mic.frame)
        }
        transcript.onCancel = { [weak self] in self?.cancelRecording() }
        asks.onStream = { [weak self] card in
            guard let self else { return }
            self.document.show(draft: self.asks.streaming[card], for: card)
            self.follow(card)
        }
        asks.onEvent = { [weak self] event, card in self?.answered(event, card) }
    }

    func micTapped() { if isRecording { finishRecording() } else { beginAsking() } }

    /// 明示した対象: 選んだもの、囲んだブロック。
    private var chosenTarget: AskCard.Target? {
        if let t = document.target(of: canvas.selection) { return t }
        guard let c = circled, let bid = c.bids.first, let block = document.region(c.rid)?.scene.block(bid) else { return nil }
        return document.target(rid: c.rid, at: block.frame.center)
    }
    /// 選んだ手書きは、文字になっていなくても見せられるように、絵にして添える（§6.5。長い辺 1,568 画素まで）。
    private var chosenPicture: Data? {
        guard !canvas.selection.strokeIDs.isEmpty, let box = document.bounds(of: canvas.selection)?.insetBy(-12) else { return nil }
        return canvas.picture(of: box, scale: min(2, 1568 / max(box.width, box.height))).pngData()
    }
    /// 再生中なら、今出ている図。
    private var playingTarget: AskCard.Target? {
        guard services.player.isPlaying, let id = services.player.model.currentFigure, let chapter = services.player.playable?.chapter,
              let figure = chapter.content.figures.first(where: { $0.id == id }), document.region(chapter.rid) != nil else { return nil }
        return .figure(rid: chapter.rid, bid: nil, uri: figure.uri)
    }

    func beginAsking(_ target: AskCard.Target? = nil, options: AskRequest.Options = []) {
        guard !isRecording, recording == nil, !session.state.isReadOnly else { return }
        guard KeyStore.isSet else { return explainAsking() }
        draft = AskDraft(target: target ?? chosenTarget, options: options, picture: target == nil ? chosenPicture : nil)
        // カードを選んでから押すと、続きの問いになる。
        if case .object(_, let oid)? = draft.target, let card = session.state.object(oid), card.objectKind == .qa { draft.following = card.text("thread") }
        // 決まる見込みの対象を、押した時点で光らせる。
        let shown = draft.target ?? targeting.decide(explicit: nil, playing: playingTarget, current: here ?? "")
        if let frame = document.frame(of: shown) { canvas.flash(frame, in: shown.rid) }
        startRecording()
    }

    /// 話した言葉を、テキストとして紙に置く。端末の中で文字にするので、API キーは要らない。
    func writeByVoice() {
        guard !isRecording, recording == nil, !session.state.isReadOnly, !services.settings.isReadOnly else { return }
        draft = AskDraft(writesAt: insertionPoint)
        startRecording()
    }

    /// キーが無いと答えは受け取れない。話し終えてから失敗しないように、録る前に知らせる。
    private func explainAsking() {
        isArmed = false
        let alert = UIAlertController(title: "Claude に質問するには、API キーが要ります",
                                      message: "このマイクは、声で Claude に質問するボタンです。答えをもらうには API キーを入れてください（使った分の料金がかかります）。\n\n話した言葉をノートに書くだけなら、キーは要りません。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "声でノートに書く", style: .default) { [weak self] _ in self?.writeByVoice() })
        alert.addAction(UIAlertAction(title: "API キーを入れる", style: .default) { [weak self] _ in
            if let self { self.presentSheet(ClaudeSettingsController(self.services), startsLarge: true) }
        })
        alert.addAction(UIAlertAction(title: "やめる", style: .cancel))
        presentSoon(alert)
    }

    private func startRecording() {
        services.player.holdForAsking()
        services.speaker.stop()
        isArmed = false
        transcript.hint = draft.writesAt == nil ? TranscriptView.askHint : "話してください。話した言葉を、ノートに書きます"
        transcript.show("")
        send(.mic)
        guard isRecording else { return services.player.resumeAfterAsking() }
        recording = Task { [weak self] in await self?.listen() }
    }

    private func listen() async {
        guard await AudioRoute.allowMicrophone() else { return fallBack("マイクを使えません。設定アプリで許可できます") }
        do {
            // 書くときは、考えながら話せるように、長めに待つ。
            for await update in try await services.dictation.start(hints: hints(), silence: draft.writesAt == nil ? 1.2 : 3) {
                guard isRecording, !Task.isCancelled else { return }
                switch update {
                case .partial(let text): transcript.show(text)
                case .level(let level): mic.level = level
                case .silence: return finishRecording()
                case .nothingHeard:
                    cancelRecording()
                    if draft.writesAt != nil { return toast("聞き取れませんでした") }
                    return toast("聞き取れませんでした", action: Command("文字で問う") { [weak self] in self?.askByText(nil) })
                case .failed: return fallBack("声の入力が止まりました")
                }
            }
        } catch { if isRecording { fallBack(services.dictation.readiness == .downloading ? "日本語の音声認識を用意しています" : "声の入力を始められません") } }
    }

    /// 声が使えないときは、文字で問えるようにする。
    private func fallBack(_ why: String) {
        let kept = draft
        cancelRecording()
        if kept.writesAt != nil { return toast(why) }
        askByText(why, kept)
    }

    /// 拾った用語と、章の見出し。
    private func hints() -> [String] {
        let picks = session.state.objects.filter { $0.objectKind == .pick }.map { $0.text("text") }
        let heads = (chapterID.flatMap { chapterContents[$0] }?.blocks ?? []).filter { ["heading", "title"].contains($0.type) }.map(\.text) + document.composed.regions.values.map(\.title)
        return SpeechHints.make(picks: picks, headings: heads)
    }

    func finishRecording() {
        guard isRecording else { return }
        send(.transcriptReady)
        Task { [weak self] in
            guard let self else { return }
            let said = try? await self.services.dictation.stop()
            self.recording = nil
            self.services.player.resumeAfterAsking()
            guard let said, !said.text.isEmpty else { self.send(.transcriptEmpty); return self.toast("聞き取れませんでした") }
            if let p = self.draft.writesAt {
                self.send(.transcriptEmpty)
                return self.place(spoken: said.text, at: p)
            }
            self.submit(said.text, engine: "apple-dictation", confidence: said.confidence)
        }
    }
    func cancelRecording() {
        recording?.cancel(); recording = nil
        send(.micCancelled)
        Task { [weak self] in
            await self?.services.dictation.cancel()
            self?.services.player.resumeAfterAsking()
        }
    }
    func askByText(_ message: String?, _ kept: AskDraft? = nil) {
        guard !session.state.isReadOnly else { return }
        guard KeyStore.isSet else { return explainAsking() }
        draft = kept ?? AskDraft(target: chosenTarget, picture: chosenPicture)
        ask("問う", message: message, placeholder: "これ、なんだっけ", done: "送る") { [weak self] text in
            guard let self, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.send(.mic); self.send(.transcriptReady)
            self.submit(text, engine: "keyboard", confidence: nil)
        }
    }

    // MARK: 指さし

    func pointed(_ n: Int, _ rid: String, _ p: Point2D) {
        guard draft.writesAt == nil else { return }
        let target = document.target(rid: rid, at: p)
        // どの図のどこを指したかも伝える（図の中の割合）。
        let frame = document.frame(of: target)
        func part(_ v: Double, _ from: Double, _ size: Double) -> Double { size > 0 ? min(1, max(0, (v - from) / size)) : 0 }
        draft.marks.append(.init(number: n, rid: rid, x: p.x, y: p.y, ref: frame == nil ? nil : target.ref(sheetID: session.manifest.sheetID.rsString),
                                 u: frame.map { part(p.x, $0.x, $0.width) } ?? 0, v: frame.map { part(p.y, $0.y, $0.height) } ?? 0))
        point(target)
    }
    func pointed(circle: [Point2D], _ rid: String) {
        guard draft.writesAt == nil else { return }
        point(document.target(rid: rid, circle: circle))
        if services.settings.keepsPointing { canvas.keep(circle, in: rid) }
    }
    private func point(_ target: AskCard.Target) {
        // 録音中に指したものが、選んであったものより優先する。
        if draft.pointed.isEmpty { draft.target = target }
        if !draft.pointed.contains(target) { draft.pointed.append(target) }
        if let frame = document.frame(of: target) { canvas.flash(frame, in: target.rid) }
    }

    // MARK: 送る

    private func submit(_ question: String, engine: String, confidence: Double?) {
        let first = targeting.decide(explicit: draft.target, playing: playingTarget, current: here ?? document.composed.scene.regions.first?.rid ?? "")
        guard let region = document.region(first.rid)?.scene else { return send(.transcriptEmpty) }
        let targets = [first] + draft.pointed.filter { $0 != first }, card = UUID()
        let (thread, closed) = threads.next(first, following: draft.following)
        if let closed { flow.close(closed) }
        let bodies = AskCard.begin(question: question, engine: engine, confidence: confidence, targets: targets, thread: thread, sheetID: session.manifest.sheetID.rsString, in: region, oid: card)
        isFollowing = true
        clearSelection()
        asks.begin(AskRequest(card: card, question: question, target: first, marks: draft.marks, options: draft.options, picture: draft.picture), card: bodies)
        follow(card)
    }

    /// 答えと対象の両方が見えるように、最小限だけ動かす。指で動かしたら、やめる。
    func follow(_ card: UUID) {
        guard isFollowing, let answer = document.frame(of: card) else { return }
        var viewport = stage.viewport.visible
        viewport.height = floor / stage.viewport.scale
        let target = document.target(ofCard: card).flatMap { t in document.frame(of: t).flatMap { f in document.composed.scene.top(of: t.rid).map { f.offsetBy(Point2D(0, $0)) } } }
        let d = LaunchTarget.follow(answer: answer, target: target, viewport: viewport)
        if abs(d) > 1 { stage.move(to: Point2D(viewport.x, viewport.y + d), animated: true) }
    }

    private func answered(_ event: ScreenEvent, _ card: UUID) {
        send(event)
        switch event {
        case .askDone:
            document.show(draft: nil, for: card)
            threads.answered()
            if let e = FlowEvents.answered(card, state: session.state) { flow.emit(e) }
            watchIdle()
        case .askFailed(let why):
            document.show(draft: nil, for: card)
            toast(why, action: KeyStore.isSet ? nil : Command("設定を開く") { [weak self] in self?.router?.openSettings() })
        case .askQueued: toast(helper == nil ? "問いは残しました。答えは、本のシートで受け取れます" : "問いはシートに残しました。つながったら送ります")
        case .askNeedsConfirm(let usd):
            confirm("費用を確かめてください", message: String(format: "この問いの見込みは $%.2f です", usd), done: "送る") { [weak self] in self?.asks.resend(card, confirmed: true) }
        case .askDismissed: document.show(draft: nil, for: card)
        default: break
        }
    }

    /// 会話の結論を、対象のそばに置いた（§15.3.3）。気に入らなければ、その場で消せる。
    func placed(conclusion oid: UUID) {
        toast("結論を置きました", action: Command("戻す") { [weak self] in self?.document.delete(Selection(objectIDs: [oid])) })
    }

    /// 続きの問いが無いまま時間がたったら、スレッドを区切る（§15.3.3）。
    private func watchIdle() {
        idleWatch?.cancel()
        idleWatch = Task { [weak self] in
            let seconds = await self?.flow.idleSeconds() ?? 90
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled else { return }
            // カードを選んでいる間は、続きを聞くところかもしれない。
            guard self.canvas.selection.isEmpty else { return self.watchIdle() }
            if let thread = self.threads.idle(seconds) { self.flow.close(thread) }
        }
    }

    // MARK: カードの上の操作

    func act(_ action: Hotspot.Action, on oid: UUID, _ rid: String) {
        guard let object = session.state.object(oid) else { return }
        switch action {
        case .speak: speak(object.text("a.smd"))
        case .retry: again(oid)
        case .send: if asks.isWaiting(oid) { asks.resend(oid, confirmed: false) } else { again(oid) }
        case .cancel: asks.cancel(oid)
        case .more: showMenu(cardCommands(oid, object, rid), at: frameOnScreen(oid))
        case .play: if Commentary.isOne(object) { play(commentary: object, rid) } else { play(recording: object) }
        case .reveal: document.set(oid, ["props.revealed": .bool(!(object.prop("revealed")?.boolValue ?? false))])
        case .keep: document.set(oid, ["props.state": "kept"])
        case .discard: document.delete(Selection(objectIDs: [oid]))
        case .open(let to): openLink(to)
        case .node(let id): if let link = Mindmap(object.props).nodes.first(where: { $0.nid == id })?.link { openLink(link) }
        }
    }
    private func again(_ card: UUID, _ options: AskRequest.Options = []) {
        guard let object = session.state.object(card), let target = document.target(ofCard: card) else { return }
        send(.askSend)
        isFollowing = true
        asks.restart(AskRequest(card: card, question: object.text("q.text"), target: target, options: options))
    }
    private func cardCommands(_ oid: UUID, _ object: SheetObject, _ rid: String) -> [Command] {
        let isLocked = object.prop("locked")?.boolValue ?? false, thread = object.text("thread")
        return [
            Command("続けて聞く", "mic") { [weak self] in self?.beginAsking(.object(rid: rid, oid: oid)) },
            Command("深く", "brain", isEnabled: !isLocked) { [weak self] in self?.again(oid, .deep) },
            Command("本全体で", "books.vertical", isEnabled: !isLocked) { [weak self] in self?.again(oid, .wholeBook) },
            Command("結論を落とす", "arrow.down.to.line", isEnabled: !thread.isEmpty) { [weak self] in self?.flow.close(thread) },
            Command(isLocked ? "固定を外す" : "固定", "lock") { [weak self] in self?.document.set(oid, ["props.locked": .bool(!isLocked)]) },
            Command("削除", "trash", isDestructive: true, isEnabled: !isLocked) { [weak self] in self?.document.delete(Selection(objectIDs: [oid])) },
        ]
    }
    func frameOnScreen(_ oid: UUID) -> CGRect {
        document.frame(of: oid).map { CGRect(stage.viewport.toView($0)).offsetBy(dx: stage.frame.minX, dy: 0).intersection(view.bounds) } ?? CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1)
    }

    /// 答えを読み上げる。もう一度押すと止まる。
    func speak(_ smd: String) {
        if services.speaker.isSpeaking { return services.speaker.stop() }
        services.player.holdForAsking()
        try? AudioRoute.activate(.listening)
        let s = services.settings
        let events = services.speaker.speak(SpeechScript.answer(smd), settings: .init(voice: s.voice.isEmpty ? nil : s.voice, rate: s.speechRate))
        Task { [weak self] in
            for await _ in events {}
            self?.services.player.resumeAfterAsking()
        }
    }

    func openLink(_ to: String) {
        // rs://sheet/<id>/r/<rid>/b/<bid>（または /o/<oid>）は、アプリの中の場所。
        guard to.hasPrefix("rs://sheet/") else {
            if let url = URL(string: to), ["http", "https"].contains(url.scheme ?? "") { UIApplication.shared.open(url) } else { toast("開けないリンクです") }
            return
        }
        let parts = to.split(separator: "?")[0].split(separator: "/").map(String.init)
        guard let id = parts.dropFirst(2).first.flatMap(UUID.init(rsString:)) else { return }
        func after(_ key: String) -> String? { parts.firstIndex(of: key).flatMap { parts.indices.contains($0 + 1) ? parts[$0 + 1] : nil } }
        guard id == session.manifest.sheetID else { router?.open(Place(.sheet(id), rid: after("r"), target: after("b").map { "b/" + $0 } ?? after("o").map { "o/" + $0 })); return }
        if let oid = after("o").flatMap(UUID.init(rsString:)), let rid = session.state.effectiveAnchor(ofObject: oid)?.rid, let f = document.region(rid)?.scene.object(oid)?.frame { return go(to: f, in: rid) }
        guard let rid = after("r") else { return }
        if let f = after("b").flatMap({ document.region(rid)?.scene.block($0)?.frame }) { go(to: f, in: rid) } else { go(to: rid) }
    }
}
