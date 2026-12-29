import Foundation
import XCTest
@testable import RKTypeset

let patternRevs = ["pt-20261229-a1b2": 3]

func fixture(_ name: String) throws -> Data {
    let u = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
    return try Data(contentsOf: u.appendingPathComponent(name))
}
func all20() throws -> PrintDoc { try RSJSON.decode(PrintDoc.self, fixture("all20.print.json")) }
func all20Wire() throws -> WireDoc { try RSJSON.decode(WireDoc.self, fixture("all20.wire.json")) }

/// 見本の図とカードの大きさ。
let sampleResources = LayoutResources(sizes: [
    "obj:77c1": Size(400, 300), "obj:77c2": Size(300, 300), "obj:9d21": Size(539, 86),
    "kocr://b0042/fig/f0041-1": Size(1200, 800), "kocr://b0042/fig/f0041-2": Size(600, 400),
])

func doc(_ blocks: [Block], eid: String = "e-1") -> PrintDoc {
    PrintDoc(eid: eid, rid: "r-ch03", chapterID: "ch03", sections: [Section(sid: "s1", blocks: blocks)])
}
func p(_ bid: String, _ s: String, src: [String] = [], lineage: [String] = [], quote: Bool = false) -> Block {
    Block(Meta(bid, src: src, lineage: lineage, quote: quote), .p(smd: s))
}

/// 目で確かめるための SVG（`RK_SVG=<書き出し先>` のときだけ使う）。
func svg(_ l: RegionLayout) -> String {
    func esc(_ s: String) -> String { s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;") }
    var o = "<svg xmlns='http://www.w3.org/2000/svg' width='\(l.width)' height='\(l.height + 20)' viewBox='0 -10 \(l.width) \(l.height + 20)'><rect y='-10' width='100%' height='100%' fill='white'/>"
    for b in l.blocks {
        o += "<rect x='\(b.frame.x)' y='\(b.frame.y)' width='\(b.frame.w)' height='\(b.frame.h)' fill='none' stroke='#8bf' stroke-width='.4'/>"
        if let f = b.figure { o += "<rect x='\(f.x)' y='\(f.y)' width='\(f.w)' height='\(f.h)' fill='#e8e8e8' stroke='#999' stroke-width='.4'/>" }
    }
    for i in l.inserts { o += "<rect x='\(i.frame.x)' y='\(i.frame.y)' width='\(i.frame.w)' height='\(i.frame.h)' fill='#fff3c0' stroke='#cc9'/>" }
    for s in l.shapes {
        if s.points.isEmpty {
            o += "<rect x='\(s.rect.x)' y='\(s.rect.y)' width='\(s.rect.w)' height='\(s.rect.h)' fill='none' stroke='\(s.kind == .word ? "#c00" : "#000")' stroke-width='\(s.line)'/>"
        } else {
            o += "<polyline points='\(s.points.map { "\($0.x),\($0.y)" }.joined(separator: " "))' fill='none' stroke='\(s.kind == .leader ? "#070" : "#000")' stroke-width='\(s.line)'/>"
        }
    }
    let heads = l.sections.compactMap(\.head)
    for r in (l.blocks + heads).flatMap({ $0.lines.flatMap(\.runs) + $0.marks }) {
        let style = "font-family='Noto Serif CJK JP' font-size='\(r.size)'\(r.bold ? " font-weight='bold'" : "")"
        if r.kind == .math { o += "<rect x='\(r.x)' y='\(r.y - r.size)' width='\(r.width)' height='\(r.size * 1.2)' fill='#dfd'/><text x='\(r.x)' y='\(r.y)' textLength='\(r.width)' lengthAdjust='spacingAndGlyphs' \(style)>\(esc(r.text))</text>"; continue }
        let us = Array(r.text.unicodeScalars)
        if r.starts.isEmpty { o += "<text x='\(r.x)' y='\(r.y)' \(style)>\(esc(r.text))</text>" }
        for (n, x) in r.offsets.enumerated() {
            let a = r.starts[n] - r.start, b = n + 1 < r.starts.count ? r.starts[n + 1] - r.start : us.count
            o += "<text x='\(r.x + x)' y='\(r.y)' \(style)\(r.voice ? " fill='#06c'" : "")>\(esc(Array(us[a..<b]).string))</text>"
        }
        if r.kind == .ruby, let n = r.note { o += "<text x='\(r.x)' y='\(r.y - r.size)' font-size='\(r.size / 2)'>\(esc(n))</text>" }
    }
    return o + "</svg>"
}
