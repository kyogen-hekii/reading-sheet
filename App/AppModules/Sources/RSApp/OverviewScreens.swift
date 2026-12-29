import RSAppCore
import RSAppLink
import RSCanvasCore
import RSFormat
import RSObjectsCore
import RSSpeech
import UIKit

/// マインドマップと音声解説（§5.11）。
extension SheetViewController {
    /// Claude に頼んで、できたら置く。一度に 1 つ。シートを閉じても、頼んだ分は最後まで続ける（費用がかかっているため）。
    /// - Returns: 始められなければ false
    private func make<Made: Sendable>(
        _ title: String, _ work: @escaping @MainActor (SheetAssistant) async -> SheetAssistant.Outcome<Made>, again: @escaping @MainActor () -> Void, done: @escaping @MainActor (Made) async -> Void
    ) -> Bool {
        guard let helper, !session.state.isReadOnly else { toast("本のシートで使えます"); return false }
        guard making == nil else { toast("いま、ほかのものを作っています"); return false }
        toaster.show(title, seconds: 3600, action: Command("やめる") { [weak self] in self?.making?.cancel(); self?.making = nil })
        view.setNeedsLayout()
        let hold = BackgroundHold(title), session = session
        making = Task { [weak self] in
            defer { hold.end(); withExtendedLifetime(session) {} }
            let result = await work(helper)
            guard !Task.isCancelled else { return }
            switch result {
            case .done(let made): await done(made)
            case .needsConfirm(let usd):
                self?.toaster.isHidden = true
                self?.confirm("費用を確かめてください", message: String(format: "見込みは $%.2f です", usd), done: "作る", again)
            case .failed(let why): self?.toast(why, action: KeyStore.isSet ? nil : Command("設定を開く") { [weak self] in self?.router?.openSettings() })
            }
            // 途中でやめて、次を頼み直しているかもしれない。
            if !Task.isCancelled { self?.making = nil }
        }
        return true
    }

    // MARK: マインドマップ

    func updateMindmap(confirmed: Bool = false) {
        _ = make("マインドマップを作っています", { await $0.updateMindmap(confirmed: confirmed) }, again: { [weak self] in self?.updateMindmap(confirmed: true) }) { [weak self] in self?.placed(mindmap: $0) }
    }
    func placed(mindmap oid: UUID) {
        toast("マインドマップを更新しました", action: Command("見る") { [weak self] in
            if let f = self?.document.region(RSID.headerRegion)?.scene.object(oid)?.frame { self?.go(to: f, in: RSID.headerRegion) }
        })
    }

    /// ノードを長押ししたときのメニュー。手で直したものは、作り直しても残る。
    func nodeCommands(_ oid: UUID, _ nid: String) -> [Command] {
        guard let object = session.state.object(oid), let node = Mindmap(object.props).node(nid) else { return [] }
        func change(_ edit: @escaping (inout Mindmap) -> Void) {
            // 名前を書いている間に作り直されていても、いまのものに当てる。
            guard let now = session.state.object(oid) else { return }
            var map = Mindmap(now.props)
            edit(&map)
            document.set(oid, map.changes)
        }
        var out: [Command] = []
        if let link = node.link { out.append(Command("開く", "arrow.up.right") { [weak self] in self?.openLink(link) }) }
        out += [
            Command("名前を変える", "pencil") { [weak self] in self?.ask("名前", text: node.label) { label in if !label.isEmpty { change { $0.rename(nid, label) } } } },
            Command("下に足す", "plus") { [weak self] in self?.ask("下に足す", placeholder: "言葉", done: "足す") { label in if !label.isEmpty { change { $0.add(label, under: nid) } } } },
            Command(node.isLocked ? "残すのをやめる" : "作り直しても残す", node.isLocked ? "lock.open" : "lock") { change { $0.lock(nid, !node.isLocked) } },
        ]
        if Mindmap(object.props).parent(of: nid) != nil { out.append(Command("消す", "trash", isDestructive: true) { change { $0.remove(nid) } }) }
        out.append(Command("マインドマップを選ぶ", "square.dashed") { [weak self] in self?.canvas.select(Selection(objectIDs: [oid])) })
        return out
    }

    // MARK: 音声解説

    func commentaryCommands(_ rid: String, isEnabled: Bool) -> [Command] {
        let made = Commentary.all(in: session.state, rid)
        var out = [Command(made.isEmpty ? "音声解説を作る" : "音声解説を作り直す", "waveform", isEnabled: isEnabled) { [weak self] in self?.makeCommentary(rid) }]
        if !made.isEmpty {
            out.append(Command("音声解説を消す", "trash", isDestructive: true, isEnabled: isEnabled) { [weak self] in self?.stopCommentary(); self?.document.delete(Selection(objectIDs: Set(made.map(\.oid)))) })
        }
        return out
    }

    /// 台本を書いてもらい、端末の声で音声にして、章の見出し帯に付ける。
    @discardableResult func makeCommentary(_ rid: String, confirmed: Bool = false) -> Bool {
        let session = session, services = services
        return make("音声解説を作っています", { await $0.commentary(rid, confirmed: confirmed) }, again: { [weak self] in self?.makeCommentary(rid, confirmed: true) }) { [weak self] made in
            let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".m4a")
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                let voice = services.settings.reading.voice
                let table = try await services.speaker.render(made.speech, to: url, chapterID: rid, settings: .init(voice: voice.isEmpty ? Speaker.voices.first?.id : voice))
                let data = try await Task.detached { try Data(contentsOf: url) }.value
                let sha = try await session.writeAsset(data, ext: "m4a")
                guard !Task.isCancelled else { return }
                self?.stopCommentary()
                session.append(made.ops(AssetInfo(sha256: sha, ext: "m4a", bytes: data.count, mime: "audio/mp4"), table, rid: rid, state: session.state))
                self?.toast("音声解説ができました", action: Command("聞く") { [weak self] in
                    if let self, let object = Commentary.all(in: self.session.state, rid).last { self.play(commentary: object, rid) }
                })
            } catch is CancellationError {} catch { self?.toast("音声にできませんでした") }
        }
    }

    /// 章の印（♪）を押した。話しているブロックを、流れに合わせて囲む。もう一度押すと止まり、続きから聞ける。
    func play(commentary object: SheetObject, _ rid: String) {
        let file = services.memo
        if heard == object.oid {
            if file.isPlaying { return file.pause() }
            if (try? file.play()) != nil { return }
        }
        guard let sha = object.asset, let url = session.assetURL(sha) else { return toast("音声がまだ届いていません") }
        services.player.pause()
        stopCommentary()
        heard = object.oid
        var now: String?
        file.onEvent = { [weak self] event in
            switch event {
            case .time(let t):
                guard let self, let bid = Commentary.block(object, at: t), bid != now else { return }
                now = bid
                self.canvas.mark(self.document.region(rid)?.scene.block(bid)?.frame, in: rid)
            case .finished, .failed: self?.stopCommentary()
            case .interrupted, .resumable: break
            }
        }
        do { try file.load(url); try file.play() } catch { stopCommentary(); return toast("音声を開けませんでした") }
        if Commentary.isStale(object, now: session.state.region(rid)?.currentEdition) {
            toast("この解説は、前の版のものです", action: Command("作り直す") { [weak self] in self?.stopCommentary(); self?.makeCommentary(rid) })
        }
    }
    func stopCommentary() {
        guard heard != nil else { return }
        heard = nil
        services.memo.pause()
        canvas.mark(nil, in: "")
    }
}
