import XCTest
import RKTypeset
@testable import RKBible
import struct RKBible.Pattern  // macOS の MacTypes.h にも同じ名前がある
// `Issue`・`JSONValue` は RKTypeset にも同じ名前の型があるので、使うものだけ取り込む
import enum RSFormat.Digest
import enum RSFormat.Schema

/// 初期在庫の出所（塾プリントの PDF・ページ・矩形・ハッシュ）が実物と合うこと。
///
/// PDF は git に入れていないので、ハッシュとページの寸法を下の表に持ち、登録データはいつも表と照らす。
/// 表そのものは、PDF があるときに実物と照らす（`testTableMatchesRealPDFs`）。
final class InventoryOriginTests: XCTestCase {
    private struct Doc { var short: String, sha256: String, pages: [Size] }
    private static let docs: [String: Doc] = [
        "handout1-juku.pdf": Doc(short: "H1", sha256: "b3cc9e23bfb17ee93082edad7feb9e130c1cac74de4dda77ee6436e663516a82",
                                 pages: [693, 734, 705, 703, 716, 697, 736, 685].map { Size($0, 1000) }),
        "handout2-juku.pdf": Doc(short: "H2", sha256: "79fbf4af9ce260386b7f9fe3a60fc1120e6c5e3740a6fb6a8bcf8bc263476e63",
                                 pages: [685, 740, 703, 729, 708, 734].map { Size($0, 1000) }),
    ]

    private func handouts() throws -> [(Pattern, Origin.Handout)] {
        try PatternCollection.initialInventory().0.entries.map { e in
            guard case .handout(let h) = e.pattern.origin else { throw Issue("test", "\(e.pattern.id) の出所が塾プリントではない") }
            return (e.pattern, h)
        }
    }

    /// 主たる矩形も、続き・別の実例の矩形も、実在するページの中に収まり、ハッシュが PDF と合う。
    func testOriginsAreInsideRealPages() throws {
        let all = try handouts()
        XCTAssertEqual(all.count, 20)
        for (p, h) in all {
            let main = Origin.Place(relation: .instance, doc: h.doc, docSha256: try XCTUnwrap(h.docSha256), page: h.page, bbox: try XCTUnwrap(h.bbox), uri: h.uri)
            for o in [main] + (h.more ?? []) {
                let at = "\(h.candidateId) \(o.uri)"
                let doc = try XCTUnwrap(Self.docs[o.doc], at)
                XCTAssertEqual(o.docSha256, doc.sha256, at)
                guard doc.pages.indices.contains(o.page - 1) else { XCTFail("\(at): ページが無い"); continue }
                let size = doc.pages[o.page - 1]
                XCTAssertTrue(o.bbox.x >= 0 && o.bbox.y >= 0 && o.bbox.w > 0 && o.bbox.h > 0, at)
                XCTAssertTrue(o.bbox.maxX <= size.w && o.bbox.maxY <= size.h, "\(at): \(size.w)×\(size.h) のページからはみ出す")
            }
            // `note` は §7.3 の表の「出所」の写し。主たるページは、その先頭に書かれたページ
            let cited = "\(try XCTUnwrap(Self.docs[h.doc]).short) p.\(h.page)"
            let note = try XCTUnwrap(p.when.note), first = try XCTUnwrap(note.range(of: #"H[12] p\.[0-9]+"#, options: .regularExpression))
            XCTAssertEqual(String(note[first]), cited, h.candidateId)
        }
    }

    /// レーン C の rs-pattern/1 の検証も通る（矩形の無い候補は、そちらでは通らない）。
    func testFilesPassSchema() throws {
        let dir = try XCTUnwrap(Bundle.rkBibleInventory).appendingPathComponent("patterns")
        for (p, _) in try handouts() {
            let data = try Data(contentsOf: dir.appendingPathComponent("\(p.id)/pattern.json"))
            XCTAssertEqual(Schema.validate(data, kind: .pattern).map(\.description), [], p.id)
        }
    }

    /// 上の表が PDF の実物と合う。PDF は `Materials/`（または環境変数 `RK_MATERIALS`）に置く。
    func testTableMatchesRealPDFs() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../..").standardized
        let dir = ProcessInfo.processInfo.environment["RK_MATERIALS"].map { URL(fileURLWithPath: $0) } ?? repo.appendingPathComponent("Materials")
        guard FileManager.default.fileExists(atPath: dir.path) else { throw XCTSkip("塾プリントの PDF が無い（\(dir.path)）") }
        for (name, doc) in Self.docs {
            let data = try Data(contentsOf: dir.appendingPathComponent(name))
            XCTAssertEqual(Digest.sha256Hex(data), doc.sha256, name)
            XCTAssertEqual(try pageSizes(data), doc.pages, name)
        }
    }

    /// この 2 つの PDF（mlkit が書いた 1.4）だけを読む: `/Kids` の順にページのオブジェクトを引き、`/MediaBox` を取り出す。
    private func pageSizes(_ pdf: Data) throws -> [Size] {
        // 1 バイト 1 文字で読めば、画像の部分があっても壊れない
        let text = try XCTUnwrap(String(data: pdf, encoding: .isoLatin1)) as NSString
        func groups(_ pattern: String) throws -> [[String]] {
            try NSRegularExpression(pattern: pattern).matches(in: text as String, range: NSRange(location: 0, length: text.length))
                .map { m in (1..<m.numberOfRanges).map { text.substring(with: m.range(at: $0)) } }
        }
        var boxes: [String: Size] = [:]
        for g in try groups(#"(?:^|[\r\n])(\d+) 0 obj\s*<</Type/Page/[^\r\n]*?/MediaBox\[0 0 (\d+) (\d+)\]"#) {
            boxes[g[0]] = Size(try XCTUnwrap(Double(g[1])), try XCTUnwrap(Double(g[2])))
        }
        let kids = try XCTUnwrap(groups(#"/Kids\[([0-9R ]+)\]"#).first?.first)
        return try kids.components(separatedBy: " 0 R").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.map { try XCTUnwrap(boxes[$0], "ページのオブジェクト \($0)") }
    }
}
