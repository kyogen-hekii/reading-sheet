import RSAppCore
import RSCanvasCore
import RSFormat
import RSObjects
import RSObjectsCore
import RSPDF
import UIKit

/// PDF 文書のページ（画面E、§4.12）。
extension SheetViewController {
    var pages: [DocPage] { DocPage.all(session.state) }
    /// 元の PDF の何枚目か（0 から）。白紙なら nil。
    func pageIndex(_ rid: String) -> Int? {
        guard case .pdf(let n)? = pages.first(where: { $0.id == rid })?.source else { return nil }
        return n
    }

    /// 目次のタブ: PDF の目次と、ページの並び。
    func pageRows() -> [RowSection] {
        guard let pdf else { return [] }
        var out: [RowSection] = []
        let outline = pdf.reader.outline
        if !outline.isEmpty {
            out.append(RowSection("目次", outline.map { item in
                Row(String(repeating: "　", count: item.level) + item.title, accessory: item.page.map { .value("\($0 + 1)") } ?? .none) { [weak self] in if let n = item.page { self?.go(to: PageOps.pdfPage(n)) } }
            }))
        }
        out.append(RowSection("ページ", footer: "長押しで、移動・複製・削除", pages.enumerated().map { n, page in
            let index: Int? = if case .pdf(let i) = page.source { i } else { nil }
            return Row("\(n + 1)", index == nil ? "白紙" : nil, symbol: "doc", accessory: page.id == here ? .check : .none) { [weak self] in self?.go(to: page.id) }.with {
                if let index { $0.picture = { [weak self] in self?.thumbnail(index) } }
                $0.menu = { [weak self] in self?.pageCommands(page.id, .zero) ?? [] }
            }
        }))
        return out
    }
    private func thumbnail(_ n: Int) -> UIImage? {
        if let have = thumbnails[n] { return have }
        let made = pdf?.reader.thumbnail(page: n, width: 72)
        thumbnails[n] = made
        return made
    }

    /// 長押しのメニューのうち、ページの操作。
    func pageCommands(_ rid: String, _ p: Point2D) -> [Command] {
        let isLocked = services.settings.isReadOnly || session.state.isReadOnly, all = pages
        guard let i = all.firstIndex(where: { $0.id == rid }) else { return [] }
        return [
            Command("この後に白紙を入れる", "doc.badge.plus", blanks(after: rid)),
            Command("前へ移す", "arrow.up", isEnabled: !isLocked && i > 0) { [weak self] in self?.append(PageOps.move(rid, after: i > 1 ? all[i - 2].id : nil, in: all)) },
            Command("後ろへ移す", "arrow.down", isEnabled: !isLocked && i + 1 < all.count) { [weak self] in self?.append(PageOps.move(rid, after: all[i + 1].id, in: all)) },
            Command("複製", "plus.square.on.square", isEnabled: !isLocked) { [weak self] in self?.copyPage(all[i]) },
            Command("ページを削除", "trash", isDestructive: true, isEnabled: !isLocked && all.count > 1) { [weak self] in
                self?.append(.pageDel(pid: rid))
                self?.toast("ページを削除しました", action: Command("取り消す") { [weak self] in self?.undo() })
            },
        ]
    }
    func pageInsertCommands() -> [Command] { [Command("白紙のページ", "doc.badge.plus", blanks(after: here))] }
    private func blanks(after rid: String?) -> [Command] {
        [(DocPage.Template.blank, "無地"), (.lined, "罫線"), (.grid, "方眼"), (.dots, "ドット")].map { template, name in
            Command(name) { [weak self] in if let self { self.append(PageOps.blank(template, after: rid, in: self.pages)) } }
        }
    }
    private func append(_ body: OpBody?) { if let body { session.append([body]) } }

    /// ページを、書き込みごと複製する。
    private func copyPage(_ page: DocPage) {
        let id = PageOps.newID(), region = document.composed.regions[page.id]
        let all = Selection(strokeIDs: Set(region?.strokes.map(\.sid) ?? []), objectIDs: Set(region?.scene.objects.map(\.oid) ?? []))
        let clip = document.copy(all), corner = document.bounds(of: all)?.origin, top = document.composed.scene.top(of: page.id) ?? 0
        session.append([PageOps.copy(page, in: pages, id: id)])
        guard let clip, let corner, let to = document.composed.scene.top(of: id) else { return }
        document.paste(clip, at: Point2D(corner.x, corner.y - top + to))
    }

    /// 選んだ所を、今の本のシートへ送る。切り抜いた絵と文字が、出典と一緒に入る（§5.3 の画面E）。
    func sendSelection() {
        guard let pdf, let box = (document.bounds(of: canvas.selection).map { b in circledFrame.map(b.union) ?? b } ?? circledFrame), let (rid, _) = document.locate(box.center),
              let top = document.composed.scene.top(of: rid), let png = canvas.picture(of: box, scale: 3).pngData() else { return }
        let text = pageIndex(rid).map { pdf.reader.text(in: box.offsetBy(Point2D(0, -top)), page: $0) } ?? ""
        clearSelection()
        router?.send(PDFExcerpt(png: png, text: text, document: pdf.manifest.id, page: rid))
    }
    /// 送られてきたものを、今見ている所に置く。
    func receive(_ excerpt: PDFExcerpt) async {
        do {
            let oid = try await document.insert(excerpt.png, info: { sha in
                guard var info = Incoming.info(excerpt.png, ext: "png", sha256: sha) else { return nil }
                info.source = excerpt.source
                return info
            }, ext: "png", at: insertionPoint, origin: "pdf")
            guard let oid else { return toast("切り抜きを置けませんでした") }
            // 文字は、絵の説明として持たせる。検索と、問いの材料になる。
            if !excerpt.text.isEmpty { document.set(oid, ["props.caption": .string(excerpt.text)]) }
            canvas.select(Selection(objectIDs: [oid]))
            toast("シートに入れました")
        } catch { toast("切り抜きを保存できませんでした") }
    }
}
