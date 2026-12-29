import RSAppCore
import RSCanvas
import RSCanvasCore
import RSFormat
import RSSpeechCore
import UIKit

/// 読む幅で開いた節（画面B の Focus。§5.1.4）。ここでは書かない。読む・問うができる。
final class FocusView: UIView {
    let rid: String, sid: String
    var onWrite: () -> Void = {}, onClose: () -> Void = {}
    private let document: SheetDocument
    private let scroll = UIScrollView(), page = PlaneStackView()
    private var shown: CGFloat = 0
    private var renderer: PlaneRenderer
    private lazy var write = UIButton.text("ここに書く", isFilled: true) { [weak self] in self?.onWrite() }
    private lazy var close = UIButton.symbol("xmark.circle.fill", "閉じる", size: 26) { [weak self] in self?.onClose() }

    init(_ document: SheetDocument, rid: String, sid: String, renderer: PlaneRenderer) {
        self.document = document; self.rid = rid; self.sid = sid; self.renderer = renderer
        super.init(frame: .zero)
        backgroundColor = renderer.tone.paper.uiColor
        page.isUserInteractionEnabled = false
        scroll.addSubview(page)
        for v in [scroll, write, close] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError("コードからだけ作る") }
    func imagesArrived() { page.imagesArrived() }

    override func layoutSubviews() {
        super.layoutSubviews()
        scroll.frame = bounds
        close.frame = CGRect(x: bounds.width - safeAreaInsets.right - 52, y: safeAreaInsets.top + CGFloat(Chrome.barHeight) + 4, width: 44, height: 44)
        let size = write.sizeThatFits(bounds.size)
        write.frame = CGRect(x: 16 + safeAreaInsets.left, y: bounds.height - safeAreaInsets.bottom - CGFloat(Chrome.handleHeight) - 60, width: size.width + 12, height: 44)
        guard shown != bounds.width, bounds.width > 0 else { return }
        shown = bounds.width
        // 本文 17pt。行が長くなりすぎないように、広い画面でも 640pt までにする。
        let width = min(640, bounds.width - safeAreaInsets.left - safeAreaInsets.right)
        guard let made = document.reading(rid: rid, sid: sid, width: Double(width)) else { return }
        page.frame = CGRect(x: (bounds.width - width) / 2, y: 0, width: width, height: made.height)
        page.show(made.planes, renderer: renderer)
        scroll.contentInset = UIEdgeInsets(top: CGFloat(Chrome.barHeight) + 52, left: 0, bottom: CGFloat(Chrome.handleHeight) + 80, right: 0)
        scroll.contentSize = CGSize(width: bounds.width, height: made.height)
    }
}

extension SheetViewController {
    func openFocus(_ rid: String, _ sid: String) {
        guard document.reading(rid: rid, sid: sid, width: 400) != nil else { return toast("版のある節だけ、読む幅で開けます") }
        clearSelection()
        if zoomWindow != nil { closeZoomWindow() }
        send(.openFocus(rid: rid, sid: sid))
        let focus = FocusView(document, rid: rid, sid: sid, renderer: services.renderer)
        focus.onClose = { [weak self] in self?.closeFocus() }
        focus.onWrite = { [weak self] in
            guard let self else { return }
            self.closeFocus()
            // その節の頭を、書くズームで出す。
            guard let frame = self.document.blocks(ofSection: sid, in: rid)?.frame, let top = self.document.composed.scene.top(of: rid) else { return }
            let scale = self.stage.zoom.scale(.write)
            self.stage.move(to: Point2D(max(0, frame.x - 8), top + frame.y - 40), scale: scale, animated: true)
        }
        // マイクと書き起こしは、この上に残す。
        view.insertSubview(focus, belowSubview: transcript)
        focusView = focus
        showCommands(); placeChips()
        view.setNeedsLayout()
    }
    func closeFocus() {
        focusView?.removeFromSuperview()
        focusView = nil
        send(.closed)
        placeChips()
    }

    // MARK: 探す（§5.9）

    func openSearch() {
        let list = ListController(title: "探す")
        var query = "", words: [String] = []
        list.list.emptyText = "本文・問答・拾い・テキスト・章の名前を探します"
        list.onSearch = { [weak list] in query = $0; list?.reload() }
        list.make = { [weak self] in
            guard let self, !query.isEmpty else { return [] }
            let hits = SheetSearch.find(query, in: self.document)
            var out = [RowSection("\(hits.count) 件", hits.prefix(200).map { hit in
                Row(hit.snippet, [self.document.region(hit.rid)?.title ?? "", hit.kind].filter { !$0.isEmpty }.joined(separator: "・")) { [weak self] in
                    self?.dismiss(animated: true)
                    self?.go(to: hit.frame, in: hit.rid)
                }
            })]
            if !words.isEmpty {
                let word = SheetSearch.fold(query)
                let found = words.enumerated().filter { $0.element.contains(word) }
                out.append(RowSection("PDF の本文", found.prefix(200).map { n, _ in
                    Row("\(n + 1) ページ") { [weak self] in self?.dismiss(animated: true); self?.go(to: PageOps.pdfPage(n)) }
                }))
            }
            return out.filter { !$0.rows.isEmpty }
        }
        // PDF の本文は、検索を開いている間に少しずつ読む。1 度に読むと、大きな文書で画面が止まる。
        if let reader = pdf?.reader {
            Task { [weak list] in
                for n in 0..<reader.pageCount {
                    guard list != nil else { return }
                    words.append(SheetSearch.fold(reader.string(page: n)))
                    if n % 4 == 3 { try? await Task.sleep(for: .milliseconds(1)) }
                    if n % 100 == 99 { list?.reload() }
                }
                list?.reload()
            }
        }
        presentSheet(list, startsLarge: true)
    }
}
