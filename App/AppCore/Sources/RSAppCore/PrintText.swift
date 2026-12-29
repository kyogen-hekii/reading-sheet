import Foundation
import RKTypeset
import RSCanvasCore
import RSFormat
import RSObjectsCore

/// カードやテキストの文を、印刷と同じエンジンで組む（`TextLayouting` の実装）。
public struct PrintTextLayouter: TextLayouting {
    public var styles: Styles
    public var metrics: any TextMetrics
    public init(styles: Styles = .provisional, metrics: any TextMetrics = FixedMetrics()) { self.styles = styles; self.metrics = metrics }

    public func layout(smd: String, width: Double, style: TextStyle, paint: Paint) -> LaidText {
        guard !smd.isEmpty else { return .empty }
        var s = styles
        s.page.marginLeft = 0; s.page.marginRight = 0
        switch style {
        case .body: break
        case .note, .caption: s.text.body = styles.text.caption
        case .title: s.text.body = styles.text.boxed
        }
        // 改行は段落の切れ目。空の行は、そのまま 1 行の間になる。
        let blocks = smd.split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { n, line in
            line.isEmpty ? Block(Meta("t\(n)"), .space(h: s.text.body.size)) : Block(Meta("t\(n)"), .p(smd: String(line)))
        }
        let layout = RKTypeset.layout(PrintDoc(eid: "", rid: "", chapterID: nil, sections: [Section(sid: "t", blocks: blocks)]), styles: s, width: width,
                                      resources: LayoutResources(metrics: metrics))
        let items = PrintArt(styles: s, paint: paint).draw(layout)
        let right = layout.blocks.flatMap { $0.lines.flatMap { $0.runs.map { $0.x + $0.width } } }.max() ?? 0
        return LaidText(width: min(width, right), height: layout.height, items: items.under + items.glyph)
    }
}

/// 組版の結果を、描く一覧に直す（§3.6 の層 1 と 3）。
struct PrintArt {
    var styles: Styles
    /// 本文の色
    var paint = Paint.text

    /// 図の中身は、参照からアセットに直せたものだけ描く。直せないものは灰色の枠。
    func draw(_ layout: RegionLayout, asset: (String) -> String? = { _ in nil }) -> PlaneList {
        var out = PlaneList()
        let words = layout.shapes.filter { $0.kind == .word }.map(\.rect)
        for section in layout.sections { if let head = section.head { out.glyph += spans(head, words: [], emphasis: .heading) } }
        for block in layout.blocks {
            if let figure = block.figure, block.kind != "keep" {
                let frame = Rect2D(figure)
                if let sha = block.figureRef.flatMap(asset) {
                    out.under.append(.image(asset: sha, frame, crop: nil, rotation: 0))
                } else {
                    out.under.append(.fill(frame, radius: 2, .placeholder))
                }
            }
            if block.kind == "callout" { out.under.append(.fill(Rect2D(block.frame), radius: 2, .noteFill)) }
            let isHeading = block.kind == "title" || block.kind == "h"
            out.glyph += spans(block, words: words, emphasis: isHeading ? .heading : .body)
        }
        for shape in layout.shapes { draw(shape, &out) }
        return out
    }

    func spans(_ block: BlockFrame, words: [Rect], emphasis: GlyphSpan.Emphasis) -> [DisplayItem] {
        spans(lines: block.lines, marks: block.marks, words: words, emphasis: emphasis)
    }

    func spans(lines: [TextLine], marks: [GlyphRun], words: [Rect] = [], emphasis: GlyphSpan.Emphasis) -> [DisplayItem] {
        var out: [DisplayItem] = []
        for run in lines.flatMap(\.runs) + marks where !run.text.isEmpty {
            // 囲みの中にあるか。枠はほんの少し大きいので、文字の真ん中で見る。
            let middle = Point(run.x + run.width / 2, run.y - run.size * 0.35)
            let isWord = words.contains { $0.contains(middle) }
            let color: Paint = switch run.kind {
            case .cite: .accent
            case .rel, .sym, .num, .label, .text, .math, .ruby: run.voice ? .voice : paint
            }
            let text = run.kind == .ruby ? run.note ?? run.text : run.text
            out.append(.glyphs(GlyphSpan(
                kind: run.kind == .math ? .math : .text, text: text, origin: Point2D(run.x, run.y), width: run.width, size: run.size, isBold: run.bold,
                paint: color, emphasis: isWord ? .keyword : emphasis, offsets: run.kind == .text ? run.offsets : [],
                starts: run.kind == .text ? run.starts.map { $0 - run.start } : [])))
        }
        return out
    }

    private func draw(_ s: Shape, _ out: inout PlaneList) {
        let r = Rect2D(s.rect), points = s.points.map(Point2D.init)
        switch s.kind {
        case .word:
            out.under.append(.fill(r, radius: 1, .wordFill))
            out.glyph.append(.stroke(r, radius: 1, width: s.line, dash: [], paint == .text ? .rule : paint))
        case .frame: out.glyph.append(.stroke(r, radius: 1.5, width: s.line, dash: [], .rule))
        case .badge: out.glyph.append(.stroke(r, radius: 1, width: s.line, dash: [], .text))
        case .slot: out.glyph.append(.stroke(r, radius: 2, width: s.line, dash: [4, 3], .secondary))
        case .underline: out.glyph.append(.line(points, width: s.line, dash: [], arrow: false, paint))
        case .rule, .bracket: out.glyph.append(.line(points, width: s.line, dash: [], arrow: false, .rule))
        case .leader: out.glyph.append(.line(points, width: s.line, dash: [], arrow: false, .secondary))
        case .dashed: out.glyph.append(.line(points, width: s.line, dash: [4, 3], arrow: false, .rule))
        case .arrow: out.glyph.append(.line(points, width: s.line, dash: [], arrow: true, .rule))
        }
    }
}
