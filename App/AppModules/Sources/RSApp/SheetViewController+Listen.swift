import RKListen
import RSAppCore
import RSCanvasCore
import RSFormat
import RSObjects
import RSObjectsCore
import RSPDF
import RSSpeech
import RSSpeechCore
import UIKit

/// 聞く・拾う（§5.5）と、パネルの中身（画面C）。
extension SheetViewController {
    func connectListening() {
        services.onPlayer.add(self) { [weak self] in self?.heard($0) }
        services.onLibrary.add(self) { [weak self] in self?.retryFigureAssets() }
        services.onAudio.add(self) { [weak self] id, p in
            guard let self, self.preparing == id else { return }
            self.audioProgress = p
            self.showPlayer()
        }
        panel.onToggle = { [weak self] in self?.togglePlay() }
        panel.onPick = { [weak self] in self?.pickNow() }
        let listen = panel.listen
        listen.onToggle = { [weak self] in self?.togglePlay() }
        listen.onSeek = { [weak self] in if let self, self.isMine { self.services.player.seek(to: $0) } }
        listen.onStep = { [weak self] in if let self, self.isMine { self.services.player.step(forward: $0) } }
        listen.onSkip = { [weak self] in if let self, self.isMine { self.services.player.skip($0) } }
        listen.rateMenu = { [weak self] in
            [0.8, 1, 1.2, 1.5, 1.75, 2].map { r in
                Command(String(format: "%.2g×", r), isOn: self?.services.settings.speechRate == r) { [weak self] in self?.services.change { $0.speechRate = r } }
            }
        }
        panel.figures.onTap = { [weak self] in self?.pick(.figure, figure: $0) }
        panel.figures.menu = { [weak self] figure in
            [
                Command("拾う", "tray.and.arrow.down") { [weak self] in self?.pick(.figure, figure: figure) },
                Command("シートに置く", "square.and.arrow.down") { [weak self] in if let self { self.place(figure, at: self.insertionPoint) } },
                Command("問う", "mic") { [weak self] in if let self { self.beginAsking(.figure(rid: self.chapterRegion, bid: nil, uri: figure.uri)) } },
            ]
        }
        panel.text.onPick = { [weak self] kind, key, word in self?.pick(kind, key: key, text: word) }
        panel.text.onAsk = { [weak self] _, word in
            // 本文の語について問う。先に拾って、それを対象にする（何について聞いたかがシートに残る）。
            guard let self, let oid = self.pick(.term, key: nil, text: word, isQuiet: true) else { return }
            self.beginAsking(.pick(rid: self.chapterRegion, oid: oid))
        }
        panel.text.onPlay = { [weak self] key in if let self, let id = self.chapterID { self.play(chapter: id, from: key) } }
    }

    // MARK: 章

    /// 再生中の章が、この本のものか（別の窓で、別の本を開いていることがある）。
    var isMine: Bool { services.player.playable?.chapter.bookID == session.manifest.bookID && isSheet }
    private var chapterRegion: String { chapterID.map(RSID.region(chapterID:)) ?? here ?? "" }

    func loadChapters() async {
        guard isSheet else { panel.listen.emptyText = "PDF 文書には、聞く章がありません"; return fillPanel() }
        panel.listen.emptyText = "本文が届いた章は、ここで聞けます"
        let found = await services.books.chapters(of: session.manifest.bookID)
        // 目次がまだ届いていなければ、シートの章を並べる。
        chapters = found.isEmpty ? session.state.regions.compactMap { r in r.chapterID.map { BookChapter(id: $0, title: r.title ?? $0) } } : found
        if let id = chapterID ?? here.flatMap({ session.state.region($0)?.chapterID }) ?? chapters.first?.id { chapterID = nil; select(chapter: id) }
        fillPanel()
    }

    /// 「今の章」を変える。再生は変えない。
    func select(chapter id: String) {
        guard chapterID != id else { return }
        chapterID = id
        fillPanel()
        loadingChapter?.cancel()
        loadingChapter = Task { [weak self] in
            guard await self?.content(of: id) != nil, let self, self.chapterID == id else { return }
            self.fillPanel()
        }
    }
    private func content(of id: String) async -> BookChapterContent? {
        if let have = chapterContents[id] { return have }
        guard let content = await services.books.content(of: session.manifest.bookID, chapter: id) else { return nil }
        chapterContents[id] = content
        return content
    }
    private func listenChapter(_ id: String) async -> ListenChapter? {
        guard let content = await content(of: id), !content.blocks.isEmpty || content.audio != nil else { return nil }
        let m = session.manifest
        return ListenChapter(bookID: m.bookID, bookTitle: m.title, chapter: chapters.first { $0.id == id } ?? BookChapter(id: id, title: id), content: content)
    }

    // MARK: 再生

    func togglePlay() {
        guard let id = chapterID else { return }
        if isMine, services.player.isPlaying { return services.player.pause() }
        play(chapter: id)
    }
    func play(chapter id: String, from key: SpeechSegment.Key? = nil) {
        let player = services.player
        services.notifier.askOnce()
        if isMine, player.chapterID == id {
            if let t = key.flatMap(player.model.table.start) { player.seek(to: t) }
            return player.play()
        }
        select(chapter: id)
        Task { [weak self] in
            guard let self, let next = await self.prepare(id) else { return }
            // 用意している間に、別の章を選んでいたら流さない。
            guard self.chapterID == id else { return }
            do { try player.load(next, at: key.flatMap(next.table.start) ?? 0); player.play() } catch { self.toast("音声を開けませんでした") }
        }
    }
    /// 音声を用意する（配送の音声、残してある音声、端末での読み上げの順）。
    @discardableResult func prepare(_ id: String, isQuiet: Bool = false) async -> Playable? {
        guard let chapter = await listenChapter(id) else {
            if !isQuiet { toast("この章の本文は、まだ届いていません") }
            return nil
        }
        if !isQuiet { preparing = id; audioProgress = 0; showPlayer() }
        defer { if preparing == id { preparing = nil; audioProgress = nil; showPlayer() } }
        do { return try await services.audio.prepare(chapter) } catch {
            if !isQuiet, !(error is CancellationError) { toast(audioFailure(error)) }
            return nil
        }
    }

    private func audioFailure(_ error: any Error) -> String {
        switch error as? SpeechError {
        case .noVoice:
            "日本語の読み上げ音声が端末にありません。設定アプリの「アクセシビリティ」→「読み上げコンテンツ」→「声」で日本語の声を入れてください"
        case .emptyScript: "この章には、読み上げる本文がありません"
        case .writeFailed:
            "読み上げ音声をファイルに書けませんでした。空き容量を確かめて、もう一度試してください"
        default: "読み上げの音声を作れませんでした。もう一度試してください"
        }
    }

    private func heard(_ event: ChapterPlayer.Event) {
        guard isMine else { return showPlayer() }
        let ids = chapters.map(\.id)
        switch event {
        case .changed: showPlayer()
        case .cue(let key):
            showPlayer()
            if chapterID == services.player.chapterID { panel.text.follow(key) }
        case .figure(let id): panel.figures.bring(id)
        case .started(let id):
            select(chapter: id)
            // 次の章を聞き始めたら、前の問答は一区切り（§15.3.3）。
            if let thread = threads.close() { flow.close(thread) }
            flow.emit(FlowEvents.chapter(.started, id, chapters: ids, state: session.state))
        case .nearEnd(let id): flow.emit(FlowEvents.chapter(.nearEnd, id, chapters: ids, state: session.state))
        case .ended(let id): ended(id, ids)
        case .failed(let why): toast(why)
        }
    }
    private func ended(_ id: String, _ ids: [String]) {
        let state = session.state, lap = max(1, state.currentLap?.number ?? 1)
        // 同じシートを 2 つの窓で開いていても、印は 1 回だけ付ける。
        if flow.isOwner, !SheetFacts.heardChapters(state, lap: lap).contains(id) { session.append([SheetFacts.heard(id, lap: lap)], group: .automatic) }
        flow.emit(FlowEvents.chapter(.ended, id, chapters: ids, state: session.state))
        showPlayer()
        let goesOn = afterChapter ?? PlayerModel.AfterChapter(rawValue: services.settings.afterChapter) ?? .stop
        if goesOn == .continue, let n = ids.firstIndex(of: id), ids.indices.contains(n + 1) { return play(chapter: ids[n + 1]) }
        // 聞き終えたら、書く側に場所を譲る（§5.3）。
        var folded = panelState
        folded.height = .folded
        set(panel: folded)
    }

    // MARK: 拾う

    /// 取っ手の「拾う」。今の図が出たばかりなら、それも選べるようにする。
    @discardableResult func pickNow() -> Bool {
        guard isMine, let draft = services.player.pick(.passage) else {
            toast("聞いているときに押すと、そのときの文を拾います")
            return false
        }
        return picked(draft) != nil
    }
    @discardableResult func pick(_ kind: PickDraft.Kind, key: SpeechSegment.Key? = nil, text: String? = nil, figure: BookFigure? = nil, isQuiet: Bool = false) -> UUID? {
        guard let id = chapterID, let content = chapterContents[id] else { return nil }
        let m = session.manifest
        let chapter = ListenChapter(bookID: m.bookID, bookTitle: m.title, chapter: chapters.first { $0.id == id } ?? BookChapter(id: id, title: id), content: content)
        let at = key ?? text.flatMap { word in content.blocks.first { SpeechScript.shown($0.text).contains(word) }?.key }
        guard let draft = chapter.pick(kind, at: at, text: text, figure: figure?.id) else { return nil }
        return picked(draft, figure: figure, isQuiet: isQuiet)
    }
    @discardableResult private func picked(_ draft: PickDraft, figure: BookFigure? = nil, isQuiet: Bool = false) -> UUID? {
        guard !session.state.isReadOnly, session.state.region(draft.rid) != nil else { toast("この章の置き場所がシートにありません"); return nil }
        let had = session.state.objects.count, oid = document.pick(draft)
        // 絵は後から届いてよい。帯には、先に札だけ出る。写せなかった分は、シートに残った拾いから次の走査で探す。
        if let figure { Task { await keepAsset(figure) } }
        if session.state.objects.count == had { if !isQuiet { toast("もう拾ってあります") }; return oid }
        targeting.recent = .init(target: .pick(rid: draft.rid, oid: oid), at: Date())
        flow.emit(FlowEvents.picked(oid, draft))
        if !isQuiet { toast("拾いました", action: Command("取り消す") { [weak self] in self?.undo() }) }
        return oid
    }
    /// 図の実体をシートの中に写す。本が消えても、図は残る。
    @discardableResult private func keepAsset(_ figure: BookFigure) async -> AssetInfo? {
        let file = figure.image
        guard let data = await Task.detached(operation: { try? Data(contentsOf: file) }).value else { return nil }
        // 拾った後に新版へ入れ替わった図を、旧版の説明文の拾いへ付けない。
        if let expected = figure.sha256, Digest.sha256Hex(data) != expected { return nil }
        guard let sha = try? await session.writeAsset(data, ext: file.pathExtension),
              let info = Incoming.info(data, ext: file.pathExtension, sha256: sha, source: figure.uri) else { return nil }
        if !session.state.assets.contains(where: { $0.src == figure.uri && $0.sha256 == sha }) { session.append([info.op], group: .automatic) }
        return info
    }
    /// 配送フォルダの走査が終わった。届かなかった間に拾った図の実体を、シートに残っている拾いから写し直す。
    private func retryFigureAssets() {
        for object in session.state.objects where object.objectKind == .pick && object.text("pk") == "figure" {
            let uri = object.prop("fig")?.stringValue ?? object.text("src")
            let expectedSHA256 = object.prop("fsha")?.stringValue
            guard !uri.isEmpty, !hasAssetCopy(uri, expectedSHA256: expectedSHA256), let chapter = session.state.region(object.bornRegion)?.chapterID else { continue }
            Task { await copyFigureAsset(uri, chapter: chapter, expectedSHA256: expectedSHA256) }
        }
    }
    private func hasAssetCopy(_ uri: String, expectedSHA256: String?) -> Bool {
        guard let asset = session.state.assets.first(where: { $0.src == uri && (expectedSHA256 == nil || $0.sha256 == expectedSHA256) }) else { return false }
        return FileManager.default.fileExists(atPath: session.assetURL(asset.sha256, ext: asset.ext).path)
    }
    private func copyFigureAsset(_ uri: String, chapter: String, expectedSHA256: String?) async {
        let parts = uri.dropFirst("kocr://".count).split(separator: "/")
        guard uri.hasPrefix("kocr://"), parts.count == 3, parts[1] == "fig" else { return }
        guard let content = await services.books.content(of: String(parts[0]), chapter: chapter), let figure = content.figures.first(where: { $0.id == String(parts[2]) }) else { return }
        if let expectedSHA256, figure.sha256 != expectedSHA256 { return }
        _ = await keepAsset(figure)
    }
    /// 図トレイの図を、シートの上に置く。
    func place(_ figure: BookFigure, at sheet: Point2D) {
        Task {
            guard let info = await keepAsset(figure), let (rid, p) = document.locate(sheet), let region = document.composed.scene.region(rid) else { return toast("図を置けませんでした") }
            let oid = UUID()
            session.append(ObjectFactory.image(info, at: p, in: region, origin: "tray", oid: oid))
            canvas.select(Selection(objectIDs: [oid]))
            targeting.recent = .init(target: .figure(rid: rid, bid: nil, uri: figure.uri), at: Date())
        }
    }

    // MARK: パネル

    /// 再生のたびに変わる所だけ。
    func showPlayer() {
        guard isViewLoaded else { return }
        let id = chapterID, title = chapters.first { $0.id == id }?.title ?? session.manifest.title, player = services.player
        let isCurrent = isMine && player.chapterID == id, canPlay = id != nil && !(chapterContents[id ?? ""]?.blocks.isEmpty ?? true)
        panel.show(chapter: title, isPlaying: isCurrent && player.isPlaying, canPlay: canPlay, progress: audioProgress)
        guard panelState.height != .folded, panelState.tab == .listen else { return }
        let text = isCurrent ? player.model.currentKey.flatMap { player.playable?.chapter.block($0) }.map { SpeechScript.shown($0.text) } : nil
        panel.listen.show(isCurrent ? player.model : PlayerModel(table: CueTable(chapterID: "", audio: "", cues: [])), rate: services.settings.speechRate, text: text ?? title, canPlay: canPlay)
    }

    func fillPanel() {
        showPlayer()
        guard panelState.height != .folded else { return }
        let content = chapterID.flatMap { chapterContents[$0] }
        switch panelState.tab {
        case .listen: break
        case .figures: panel.figures.show(content?.figures ?? [])
        case .text:
            panel.text.show(content?.blocks ?? [])
            if isMine, services.player.chapterID == chapterID { panel.text.follow(services.player.model.currentKey) }
        case .contents: panel.contents.sections = contentsRows()
        case .picks: panel.picks.sections = pickRows()
        case .patterns: showPatternTab()
        }
    }

    private func contentsRows() -> [RowSection] {
        if pdf != nil { return pageRows() }
        let state = session.state, heard = SheetFacts.heardChapters(state, lap: max(1, state.currentLap?.number ?? 1))
        let listed = Set(chapters.map { RSID.region(chapterID: $0.id) })
        let extra = state.regions.filter { !listed.contains($0.rid) && !$0.isHidden }
        func row(_ rid: String, _ title: String, _ chapter: String?) -> Row {
            let region = state.region(rid)
            var notes: [String] = []
            if let c = chapter, heard.contains(c) { notes.append("聞いた") }
            if region?.currentEdition != nil { notes.append("版あり") }
            return Row(title, notes.isEmpty ? nil : notes.joined(separator: "・"), symbol: chapter != nil && services.player.chapterID == chapter && isMine ? "speaker.wave.2" : nil, accessory: rid == here ? .check : .none) { [weak self] in
                guard let self else { return }
                if let chapter { self.select(chapter: chapter) }
                if region != nil { self.go(to: rid) }
            }.with {
                let isSheet = self.isSheet
                $0.menu = { [weak self] in [Command("聞く", "play", isEnabled: chapter != nil) { if let chapter { self?.play(chapter: chapter) } }]
                    + (isSheet && region != nil ? [
                        Command("この章を清書", "wand.and.stars") { self?.startJob(.typeset, .region(rid)) },
                        Command("版の履歴", "clock.arrow.circlepath") { self?.openHistory(rid) },
                    ] : []) }
            }
        }
        var out: [RowSection] = []
        if !extra.isEmpty { out.append(RowSection(extra.map { row($0.rid, $0.title ?? $0.rid, nil) })) }
        out.append(RowSection("章", footer: isSheet ? "長押しで、聞く・清書・版の履歴" : nil, chapters.map { row(RSID.region(chapterID: $0.id), $0.title, $0.id) }))
        out.append(RowSection([Row("リージョンを足す", symbol: "plus") { [weak self] in
            self?.ask("リージョンを足す", placeholder: "名前", done: "足す") { [weak self] name in if !name.isEmpty { self?.addRegion(name) } }
        }]))
        return out
    }
    private func addRegion(_ title: String) {
        let last = session.state.regions.last?.order, rid = "r-" + RSID.random(8)
        session.append([.regionAdd(RegionAdd(rid: rid, kind: "custom", chapterID: nil, title: title, order: FractionalIndex.between(last, nil) ?? (last ?? "a") + "5"))])
        go(to: rid, animated: false)
    }

    private func pickRows() -> [RowSection] {
        let rid = chapterRegion, state = session.state
        let here = state.objects.filter { $0.objectKind?.isFlowing == true && state.effectiveAnchor(ofObject: $0.oid)?.rid == rid }
        func rows(_ list: [SheetObject]) -> [Row] {
            list.map { o in
                let (title, note): (String, String?) = switch o.objectKind {
                case .qa: (o.text("q.text"), SpeechScript.shown(o.text("a.smd")).split(separator: "\n").first.map(String.init))
                case .concl: (SpeechScript.shown(o.text("smd")), "結論")
                default: (o.text("text").isEmpty ? "図" : o.text("text"), ["term": "用語", "passage": "文", "figure": "図"][o.text("pk")])
                }
                return Row(title, note) { [weak self] in self?.show(object: o.oid, in: rid) }.with {
                    $0.isDimmed = o.text("state") == "woven" || o.text("vis") == "woven"
                    $0.swipe = [Command("削除", isDestructive: true) { [weak self] in self?.document.delete(Selection(objectIDs: [o.oid])) }]
                }
            }
        }
        func isWoven(_ o: SheetObject) -> Bool { o.text("state") == "woven" || o.text("vis") == "woven" }
        let picks = here.filter { $0.objectKind == .pick && !isWoven($0) }, answers = here.filter { $0.objectKind != .pick && !isWoven($0) }, woven = here.filter(isWoven)
        return [("拾い", picks), ("問答と結論", answers), ("版に入ったもの", woven)].filter { !$0.1.isEmpty }.map { RowSection($0.0, rows($0.1)) }
    }
    func show(object oid: UUID, in rid: String) {
        if let f = document.region(rid)?.scene.object(oid)?.frame { go(to: f, in: rid) } else { go(to: rid, at: .pickStrip) }
    }
}
