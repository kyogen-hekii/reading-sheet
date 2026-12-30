import PhotosUI
import RSAppCore
import RSAppLink
import RSCanvas
import RSCanvasCore
import RSExport
import RSFormat
import RSObjects
import RSObjectsCore
import RSPDF
import RSSpeech
import UIKit
import UniformTypeIdentifiers

/// 貼る・置く・選んだものの操作・メニュー（§5.2、§5.7、§5.9）。
extension SheetViewController {
    // MARK: 置く場所

    /// 今触っている点の近く。見えていなければ、画面の真ん中。
    var insertionPoint: Point2D {
        let seen = stage.viewport.visible
        if let p = lastTouch, seen.contains(p) { return p }
        return seen.center
    }
    private func at(_ sheet: Point2D, _ body: (RegionScene, Point2D) -> [OpBody]) {
        guard let (rid, p) = document.locate(sheet), let region = document.composed.scene.region(rid) else { return }
        session.append(body(region, p))
    }

    /// 拡大しているときも、文が画面の右へ出ない所と幅。
    private func textSpot(_ p: Point2D) -> (Point2D, width: Double) {
        let seen = stage.viewport.visible, width = min(240, max(120, seen.maxX - p.x - 12))
        return (Point2D(max(min(p.x, seen.x + 12), min(p.x, seen.maxX - width - 12)), p.y), width)
    }
    /// 話した言葉を置く。続けて話したら、その下に並べる。
    func place(spoken text: String, at p: Point2D) {
        let (start, width) = textSpot(p)
        guard let oid = document.write(spoken: text, at: start, width: width), let frame = document.frame(of: oid) else { return toast("ノートに書けませんでした") }
        lastTouch = Point2D(frame.x, frame.maxY + 8)
        // 下へずれて見えなくなったら、見える所まで動かす。
        let seen = stage.viewport.visible, height = floor / stage.viewport.scale
        if frame.maxY > seen.y + height { stage.move(to: Point2D(seen.x, frame.maxY + 40 - height), animated: true) }
        toast("ノートに書きました", action: Command("戻す") { [weak self] in self?.document.delete(Selection(objectIDs: [oid])) })
    }

    // MARK: 長押し

    func pressed(at view: CGPoint) {
        guard !isRecording, let (rid, p) = document.locate(stage.viewport.toSheet(view.core)) else { return }
        let sheet = stage.viewport.toSheet(view.core)
        lastTouch = sheet
        let isLocked = services.settings.isReadOnly || session.state.isReadOnly
        if !isLocked, let hit = document.hotspot(rid: rid, at: p, scale: stage.viewport.scale), case .node(let nid) = hit.action {
            return showMenu(nodeCommands(hit.oid, nid), at: CGRect(origin: view, size: CGSize(width: 1, height: 1)).offsetBy(dx: stage.frame.minX, dy: 0))
        }
        var commands = [
            Command("貼り付け", "doc.on.clipboard", isEnabled: !isLocked && services.clipboard.hasContent) { [weak self] in self?.paste(at: sheet) },
            Command("ここに問う", "mic") { [weak self] in if let self { self.beginAsking(self.document.target(rid: rid, at: p)) } },
        ]
        if document.region(rid)?.scene.eid != nil {
            commands.append(Command("余白を開く", "arrow.up.and.down", isEnabled: !isLocked) { [weak self] in self?.document.openSpace(rid: rid, at: p) })
            if let sid = document.section(rid: rid, at: p) {
                commands += [
                    Command("読む幅で開く", "text.justify") { [weak self] in self?.openFocus(rid, sid) },
                    Command("この節を清書", "wand.and.stars", isEnabled: !isLocked) { [weak self] in self?.startJob(.typeset, .section(rid: rid, sid: sid)) },
                ]
            }
        }
        if isSheet {
            commands += [
                Command("この章を清書", "wand.and.stars", isEnabled: !isLocked) { [weak self] in self?.startJob(.typeset, .region(rid)) },
                Command("この章を型にする", "square.on.square.dashed", isEnabled: document.allBlocks(of: rid) != nil) { [weak self] in
                    guard let self else { return }
                    self.circled = self.document.allBlocks(of: rid)
                    self.send(.selected)
                    self.nominate()
                },
                Command("版の履歴", "clock.arrow.circlepath") { [weak self] in self?.openHistory(rid) },
            ]
            if document.region(rid)?.scene.eid != nil { commands += commentaryCommands(rid, isEnabled: !isLocked) }
        } else {
            commands += pageCommands(rid, p)
        }
        commands.append(Command("挿入", "plus", insertCommands()))
        showMenu(commands, at: CGRect(origin: view, size: CGSize(width: 1, height: 1)).offsetBy(dx: stage.frame.minX, dy: 0))
    }

    // MARK: 貼る

    func paste(at sheet: Point2D? = nil) {
        let p = sheet ?? insertionPoint
        if let own = services.clipboard.own { return pasteOwn(own, at: p) }
        let providers = services.clipboard.foreign
        Task { await receive(await Incoming.read(providers), at: p, origin: "paste") }
    }
    private func pasteOwn(_ clip: Clipping, at p: Point2D) { place(clip, at: p) { [services] in services.assetURL($0) } }
    /// - Parameter file: このシートに無いアセットの、ある所
    func place(_ clip: Clipping, at p: Point2D, file: @escaping @MainActor (String) -> URL?) {
        let missing = clip.assets.subtracting(session.state.assets.map(\.sha256))
        Task {
            // 別のシートで写したものは、絵の実体も持ってくる。
            for sha in missing { if let url = file(sha), let data = try? Data(contentsOf: url) {
                let ext = url.pathExtension
                if (try? await session.writeAsset(data, ext: ext)) != nil, let info = Incoming.info(data, ext: ext, sha256: sha) { session.append([info.op], group: .automatic) }
            } }
            canvas.select(document.paste(clip, at: p))
        }
    }

    /// 外から来たものを置く。複数あれば、少しずつずらして重ねる。
    func receive(_ items: [Incoming], at p: Point2D, origin: String) async {
        guard !items.isEmpty else { return toast("受け取れる中身がありませんでした") }
        var made: [UUID] = []
        for (n, item) in items.enumerated() {
            let to = p + Point2D(14, 14) * Double(n)
            switch item {
            case .picture(let data, let ext):
                do {
                    let oid = try await document.insert(data, info: { Incoming.info(data, ext: ext, sha256: $0) }, ext: ext, at: to, origin: origin)
                    if let oid { made.append(oid) } else { toast("絵として読めませんでした") }
                } catch { toast("絵を保存できませんでした") }
            case .text(let text): at(to) { ObjectFactory.text(Smd.escape(text), at: $1, in: $0) }
            case .link(let url): at(to) { ObjectFactory.link(to: url.absoluteString, label: url.host() ?? url.absoluteString, at: $1, in: $0) }
            case .pdf(let data, let name):
                confirm("PDF を取り込みますか", message: name, done: "取り込む") { [weak self] in self?.router?.importPDF(data, name: name) }
            }
        }
        if let last = made.last {
            canvas.select(Selection(objectIDs: Set(made)))
            // 貼ったばかりのものは、次の問いの対象になる（60 秒の間）。
            if let rid = session.state.effectiveAnchor(ofObject: last)?.rid { targeting.recent = .init(target: document.target(rid: rid, object: last), at: Date()) }
        }
    }

    // MARK: ＋

    func insertCommands() -> [Command] {
        let p = insertionPoint
        var out = [
            Command("写真", "photo") { [weak self] in self?.pickPhotos(PHPickerFilter.images) },
            Command("最近のスクショ", "camera.viewfinder") { [weak self] in self?.pickPhotos(PHPickerFilter.screenshots) },
            Command("カメラ", "camera", isEnabled: UIImagePickerController.isSourceTypeAvailable(.camera)) { [weak self] in self?.openCamera() },
            Command("書類をスキャン", "doc.viewfinder", isEnabled: DocumentScanner.isAvailable) { [weak self] in self?.scan() },
            Command("ファイル", "folder") { [weak self] in self?.pickFile() },
            Command("テキスト", "textformat") { [weak self] in
                guard let self else { return }
                // 空のまま閉じたら消えるので、先に置いてから書く。
                let oid = UUID(), (start, width) = self.textSpot(p)
                self.at(start) { ObjectFactory.text(" ", at: $1, in: $0, width: width, oid: oid) }
                self.edit(oid)
            },
            Command("声で書く", "mic.badge.plus") { [weak self] in self?.writeByVoice() },
            Command("テープ", "rectangle.fill") { [weak self] in self?.at(p) { region, q in ObjectFactory.tape(Rect2D(q.x - 80, q.y - 10, 160, 20), in: region) } },
            Command("リンク", "link") { [weak self] in
                self?.ask("リンク", placeholder: "https://", done: "置く") { [weak self] text in
                    guard !text.isEmpty else { return }
                    self?.at(p) { ObjectFactory.link(to: text, label: "", at: $1, in: $0) }
                }
            },
            Command("図の空枠", "rectangle.dashed") { [weak self] in
                self?.ask("図の空枠", message: "あとで何を置くか", done: "置く") { [weak self] hint in self?.at(p) { ObjectFactory.figslot(hint: hint, at: $1, in: $0) } }
            },
            Command("要素", "square.grid.2x2") { [weak self] in self?.openElements() },
            Command(services.recorder.isRecording ? "録音を止める" : "録音", services.recorder.isRecording ? "stop.circle" : "record.circle") { [weak self] in self?.toggleRecording() },
        ]
        if !isSheet { out += pageInsertCommands() }
        return out
    }

    // MARK: 選んだもの

    func selectionCommands() -> [Command] {
        let s = canvas.selection, isLocked = services.settings.isReadOnly || session.state.isReadOnly
        var out = [Command("問う", "mic") { [weak self] in self?.beginAsking() }]
        if isSheet {
            if let c = circled {
                let sections = document.sections(of: c)
                out += [
                    Command("型にする", "square.on.square.dashed") { [weak self] in self?.nominate() },
                    Command("清書", "wand.and.stars", isEnabled: !isLocked) { [weak self] in self?.startJob(.typeset, sections.count == 1 ? .section(rid: c.rid, sid: sections[0]) : .region(c.rid)) },
                    Command("型を当てる", "rectangle.on.rectangle", isEnabled: !isLocked) { [weak self] in self?.startJob(.pattern, sections.count == 1 ? .section(rid: c.rid, sid: sections[0]) : .region(c.rid)) },
                ]
            }
        } else if !s.isEmpty || circled != nil {
            out.append(Command("シートへ送る", "arrow.up.forward.square") { [weak self] in self?.sendSelection() })
        }
        guard !s.isEmpty else { return out }
        if let oid = s.objectIDs.first, s.count == 1, let object = session.state.object(oid) {
            switch object.objectKind {
            case .text: out.append(Command("書き直す", "pencil") { [weak self] in self?.edit(oid) })
            case .image, .figure: out.append(Command("切り抜き", "crop") { [weak self] in self?.crop(oid) })
            default: break
            }
        }
        if s.count == 1, let sid = s.strokeIDs.first, let found = recording(behind: sid) {
            out.append(Command("このときの録音", "waveform") { [weak self] in self?.play(recording: found.object, from: found.time) })
        }
        if !s.strokeIDs.isEmpty {
            out.append(Command("色", "paintpalette", tool.presets.enumerated().map { n, p in
                var c = Command("ペン \(n + 1) の色", "circle.fill") { [weak self] in self?.document.recolor(s, p.color) }
                if p.color.count > 2 { c.tint = UIColor(red: p.color[0], green: p.color[1], blue: p.color[2], alpha: 1) }
                return c
            }))
        }
        out += [
            Command("複製", "plus.square.on.square", isEnabled: !isLocked) { [weak self] in if let self { self.canvas.select(self.document.duplicate(s)) } },
            Command("削除", "trash", isDestructive: true, isEnabled: !isLocked) { [weak self] in self?.document.delete(s); self?.clearSelection() },
            Command("そのほか", "ellipsis", [
                Command("コピー", "doc.on.doc") { [weak self] in self?.copy(s) },
                Command("カット", "scissors", isEnabled: !isLocked) { [weak self] in self?.copy(s); self?.document.delete(s); self?.clearSelection() },
                Command("テキストにする", "character.cursor.ibeam", isEnabled: !isLocked && !s.strokeIDs.isEmpty) { [weak self] in self?.convertToText(s) },
                Command("要素に残す", "square.grid.2x2") { [weak self] in self?.keepAsElement(s) },
                Command("画像にして共有", "square.and.arrow.up") { [weak self] in self?.shareSelection() },
            ] + (s.objectIDs.count == 1 && s.strokeIDs.isEmpty ? [
                Command("いちばん上へ", "square.3.layers.3d.top.filled") { [weak self] in self?.document.reorder(s.objectIDs.first!, toFront: true) },
                Command("いちばん下へ", "square.3.layers.3d.bottom.filled") { [weak self] in self?.document.reorder(s.objectIDs.first!, toFront: false) },
            ] : [])),
        ]
        return out
    }

    func copy(_ s: Selection) {
        guard let clip = document.copy(s), let box = document.bounds(of: s) else { return }
        let text = s.objectIDs.compactMap { session.state.object($0) }.map { $0.text("smd") + $0.text("text") }.filter { !$0.isEmpty }.joined(separator: "\n")
        services.clipboard.put(clip, picture: canvas.picture(of: box.insetBy(-4), scale: 3), text: text)
        toast("コピーしました")
    }
    private func shareSelection() {
        guard let box = document.bounds(of: canvas.selection) else { return }
        PrintSheet.share([canvas.picture(of: box.insetBy(-6), scale: 4)], from: self, at: commandBar)
    }

    // MARK: 書き直す・切り抜く

    func edit(_ oid: UUID) {
        guard let object = session.state.object(oid), let frame = document.frame(of: oid) else { return }
        clearSelection()
        // 書いている間、隠れないように、上の 3 分の 1 に置く。
        let v = stage.viewport
        if Double(view.bounds.height) * 0.45 < v.toView(frame.origin).y { stage.move(to: Point2D(v.offset.x, frame.y - v.visible.height * 0.3), animated: false) }
        let editor = TextEditorView(text: object.text("smd").trimmingCharacters(in: .whitespaces), frame: CGRect(stage.viewport.toView(frame)), scale: stage.viewport.scale,
                                    style: TextStyle(rawValue: object.text("style")) ?? .body, tone: tone) { [weak self] text in
            self?.editor = nil
            self?.document.setText(oid, text)
        }
        stage.addSubview(editor)
        self.editor = editor
        editor.begin()
    }
    func crop(_ oid: UUID) {
        guard let object = session.state.object(oid), let rid = session.state.effectiveAnchor(ofObject: oid)?.rid, let region = document.region(rid)?.scene,
              let local = region.object(oid)?.frame, let frame = document.frame(of: oid) else { return }
        clearSelection()
        let editor = CropView(frame: CGRect(stage.viewport.toView(frame))) { [weak self] part in
            self?.editor = nil
            if let part, let body = ObjectFactory.crop(object, frame: local, to: part, in: region) { self?.session.append([body]) }
        }
        stage.addSubview(editor)
        self.editor = editor
        toast("四隅を動かして、外側をタップすると決まります")
    }
    func finishEditing(_ editor: UIView) {
        if let e = editor as? TextEditorView { e.finish() }
        if let e = editor as? CropView { e.commit() }
        _ = becomeFirstResponder()
    }

    // MARK: 取り込み

    private func pickPhotos(_ filter: PHPickerFilter) {
        var config = PHPickerConfiguration()
        config.filter = filter; config.selectionLimit = 10
        let picker = PHPickerViewController(configuration: config), p = insertionPoint
        let relay = PickerRelay { [weak self] providers in
            guard !providers.isEmpty else { return }
            Task { await self?.receive(await Incoming.read(providers), at: p, origin: "photo") }
        }
        picker.delegate = relay
        hold(relay)
        present(picker, animated: true)
    }
    private func openCamera() {
        let camera = UIImagePickerController(), p = insertionPoint
        camera.sourceType = .camera
        let relay = PickerRelay(photo: { [weak self] image in
            if let item = Incoming.photo(image) { Task { await self?.receive([item], at: p, origin: "camera") } }
        })
        camera.delegate = relay
        hold(relay)
        present(camera, animated: true)
    }
    private func pickFile() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image, .pdf, .plainText], asCopy: true), p = insertionPoint
        let relay = PickerRelay(files: { [weak self] urls in
            Task {
                var items: [Incoming] = []
                for url in urls {
                    guard let data = try? Data(contentsOf: url), let type = UTType(filenameExtension: url.pathExtension) else { continue }
                    if type.conforms(to: .pdf) { items.append(.pdf(data, name: url.deletingPathExtension().lastPathComponent)) } else if type.conforms(to: .image) { Incoming.picture(data, type).map { items.append($0) } } else if let text = String(data: data, encoding: .utf8) { items.append(.text(text)) }
                }
                await self?.receive(items, at: p, origin: "file")
            }
        })
        picker.delegate = relay
        hold(relay)
        present(picker, animated: true)
    }
    private func scan() {
        let scanner = DocumentScanner(), p = insertionPoint
        hold(scanner)
        scanner.present(from: self) { [weak self] result in
            switch result {
            case .page(let image)?: if let item = Incoming.photo(image) { Task { await self?.receive([item], at: p, origin: "scan") } }
            case .document(let data, let title)?: self?.router?.importPDF(data, name: title)
            case nil: break
            }
        }
    }
    /// 選択の画面が出ている間、delegate を持っておく（UIKit は弱い参照しか持たない）。
    private func hold(_ relay: AnyObject) { heldRelay = relay }

    // MARK: 録音

    private func toggleRecording() {
        let recorder = services.recorder
        if recorder.isRecording {
            let p = insertionPoint, startedAt = recorder.startedAt
            guard let (url, seconds) = recorder.stop() else { return }
            Task {
                guard let data = try? Data(contentsOf: url), let sha = try? await session.writeAsset(data, ext: "m4a") else { return toast("録音を保存できませんでした") }
                try? FileManager.default.removeItem(at: url)
                at(p) { ObjectFactory.recording(AssetInfo(sha256: sha, ext: "m4a", bytes: data.count, mime: "audio/mp4"), seconds: seconds, startedAt: startedAt, at: $1, in: $0) }
            }
            return
        }
        Task { [self] in
            guard await AudioRoute.allowMicrophone() else { return toast("マイクを使えません。設定アプリで許可できます") }
            services.player.pause()
            do {
                try await recorder.start(to: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".m4a"))
                toaster.show("録音しています", seconds: 3600, action: Command("止める") { [weak self] in self?.toggleRecording() })
                view.setNeedsLayout()
            } catch { toast("録音を始められませんでした") }
        }
    }

    // MARK: ⋯

    func moreCommands() -> [Command] {
        let s = services.settings
        var out = [
            Command("探す", "magnifyingglass") { [weak self] in self?.openSearch() },
            Command("ズームウィンドウ", "plus.magnifyingglass", isOn: zoomWindow != nil) { [weak self] in self?.toggleZoomWindow() },
            Command("定規", "ruler", isOn: tool.isRulerActive) { [weak self] in if let self { var t = self.tool; t.isRulerActive.toggle(); self.choose(t) } },
            Command("レーザーポインタ", "cursorarrow.rays", isOn: tool.mode == .laser) { [weak self] in if let self { var t = self.tool; t.mode = t.mode == .laser ? .pen : .laser; self.choose(t) } },
            Command("読み取り専用", "lock", isOn: s.isReadOnly) { [weak self] in self?.services.change { $0.isReadOnly.toggle() } },
        ]
        if isSheet {
            out.append(Command("暗い紙", "moon", isOn: s.isDarkPaper) { [weak self] in self?.services.change { $0.isDarkPaper.toggle() } })
            out.insert(Command("赤ペン（校正）", "pencil.tip.crop.circle.badge.plus", isOn: tool.mode == .akapen) { [weak self] in
                if let self { var t = self.tool; t.mode = t.mode == .akapen ? .pen : .akapen; self.choose(t) }
            }, at: 1)
            if screen == .akapen { out.insert(Command("赤ペンを反映", "checkmark.circle") { [weak self] in if let self, let rid = self.here { self.startJob(.akapen, .region(rid)) } }, at: 1) }
            out += [
                Command("全体を清書", "wand.and.stars") { [weak self] in self?.startJob(.typeset, .sheet) },
                Command("マインドマップを更新", "point.3.connected.trianglepath.dotted") { [weak self] in self?.updateMindmap() },
                Command("運び方", "point.topleft.down.to.point.bottomright.curvepath") { [weak self] in self?.openFlowSheet() },
            ]
        }
        out += [
            Command("書き出し", "square.and.arrow.up", [
                Command(isSheet ? "PDF（A4 で分ける）" : "PDF（書き込みつき）", "doc") { [weak self] in if let self { self.export(self.isSheet ? .a4 : .perRegion) } },
                Command("PDF（1 枚の長いページ）", "doc.plaintext") { [weak self] in self?.export(.long) },
                Command("この章の画像", "photo") { [weak self] in self?.exportPicture() },
                Command("印刷", "printer") { [weak self] in if let self { self.export(self.isSheet ? .a4 : .perRegion, prints: true) } },
            ]),
            Command("設定", "gearshape") { [weak self] in self?.router?.openSettings() },
        ]
        return out
    }

    // MARK: 書き出し

    var exportSheet: ExportSheet {
        let records = Dictionary(uniqueKeysWithValues: session.state.strokes.compactMap { s in session.ink(s.sid).map { (s.sid, $0) } })
        return ExportSheet(title: session.manifest.title, scene: document.composed.scene, regions: document.composed.regions.mapValues(\.stage), records: records, images: services.images.immediate)
    }
    func export(_ paging: SheetExporter.Paging, prints: Bool = false) {
        let sheet = exportSheet, name = session.manifest.title.replacingOccurrences(of: "/", with: "・")
        let url = FileManager.default.temporaryDirectory.appending(path: (name.isEmpty ? "シート" : name) + ".pdf")
        toast("書き出しています")
        Task {
            do {
                try await SheetExporter().writePDF(sheet, paging: paging, to: url)
                if prints { PrintSheet.print(url, title: sheet.title) } else { PrintSheet.share([url], from: self, at: topBar) }
            } catch { toast("書き出せませんでした") }
        }
    }
    private func exportPicture() {
        guard let rid = here, let area = document.composed.scene.frame(of: rid) else { return }
        let sheet = exportSheet
        Task {
            // 長い章でも、絵の大きさが上限を超えないようにする。
            guard let png = await SheetExporter().png(sheet, area: area, scale: min(3, 12_000 / max(area.height, 1))), let image = UIImage(data: png) else { return toast("書き出せませんでした") }
            PrintSheet.share([image], from: self, at: topBar)
        }
    }
    /// `view/` の派生物（§4.15）。
    func writeViewFiles() async {
        guard let session = session as? StoreSheetSession else { return }
        let markdown = SheetMarkdown.make(manifest: session.manifest, state: session.state, resources: document.resources)
        try? await ViewFiles { name, data in try session.writeView(name, data) }.write(exportSheet, markdown: markdown)
    }
}

/// 選択の画面からの返事を受ける。
final class PickerRelay: NSObject, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate, UIDocumentPickerDelegate {
    private var onProviders: (@MainActor ([NSItemProvider]) -> Void)?, onPhoto: (@MainActor (UIImage) -> Void)?, onFiles: (@MainActor ([URL]) -> Void)?
    init(_ providers: @escaping @MainActor ([NSItemProvider]) -> Void) { onProviders = providers }
    init(photo: @escaping @MainActor (UIImage) -> Void) { onPhoto = photo }
    init(files: @escaping @MainActor ([URL]) -> Void) { onFiles = files }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        onProviders?(results.map(\.itemProvider))
    }
    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        if let image = info[.originalImage] as? UIImage { onPhoto?(image) }
    }
    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { picker.dismiss(animated: true) }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { onFiles?(urls) }
}
