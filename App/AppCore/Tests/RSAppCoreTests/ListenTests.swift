import Foundation
import RSFormat
import RSObjectsCore
import RSSpeechCore
import Testing
@testable import RSAppCore

@Suite("聞く章")
struct ListenTests {
    let chapter = ListenChapter(bookID: "b0042", bookTitle: "本", chapter: .init(id: "ch03", title: "第3章"), content: .init(
        blocks: [
            .init(key: .init(seq: 41, idx: 0), type: "heading", text: "飽和"),
            .init(key: .init(seq: 41, idx: 1), type: "text", text: "蒸気圧は温度で決まる。"),
            .init(key: .init(seq: 41, idx: 2), type: "figure", text: "図 3-1"),
            .init(key: .init(seq: 42, idx: 0), type: "text", text: "次の段落。"),
        ],
        figures: [.init(id: "f0041-1", uri: "kocr://b0042/fig/f0041-1", caption: "蒸気圧曲線", image: URL(filePath: "/f.png"), sha256: "abc123", key: .init(seq: 41, idx: 2))]))

    @Test("音声のファイル名は、読む文と声で決まる") func name() {
        let base = chapter.cacheName(.init())
        #expect(base.count == 32 && base == chapter.cacheName(.init()))
        #expect(base != chapter.cacheName(.init(voice: "x")))
        #expect(base != chapter.cacheName(.init(figures: .caption)))
        var fixed = chapter
        fixed.content.blocks[1].text = "蒸気圧は温度だけで決まる。"
        #expect(base != fixed.cacheName(.init()))
        var renamed = chapter
        renamed.content.figures[0].caption = "別の説明"
        #expect(base == renamed.cacheName(.init()))
    }

    @Test("今の区間から、文・用語・図を拾える") func pick() throws {
        let passage = try #require(chapter.pick(.passage, at: .init(seq: 41, idx: 1)))
        #expect(passage.source == "kocr://b0042/b/41-1" && passage.text == "蒸気圧は温度で決まる。" && passage.rid == RSID.region(chapterID: "ch03"))
        #expect(chapter.pick(.term, at: .init(seq: 41, idx: 1), text: " 蒸気圧 ")?.text == "蒸気圧")
        #expect(chapter.pick(.term, at: .init(seq: 41, idx: 1)) == nil)
        let figure = try #require(chapter.pick(.figure, at: nil, figure: "f0041-1"))
        #expect(figure.figure == "kocr://b0042/fig/f0041-1" && figure.text == "蒸気圧曲線" && figure.figureSHA256 == "abc123")
        let ops = ObjectFactory.pick(figure, order: 0)
        guard case .objAdd(let added) = ops.first else { Issue.record("pick は objAdd"); return }
        #expect(added.props["fsha"]?.stringValue == "abc123")
        #expect(chapter.pick(.passage, at: .init(seq: 99, idx: 0)) == nil)
    }

    @Test("区間ごとに進む・戻る") func step() {
        let t = CueTable(chapterID: "ch03", audio: "a", cues: [0, 5, 9].map { .init(key: .init(seq: 1, idx: Int($0)), start: $0, end: $0 + 3) })
        #expect(ListenChapter.step(t, from: 1, forward: true) == 5)
        #expect(ListenChapter.step(t, from: 9.5, forward: true) == 12)
        #expect(ListenChapter.step(t, from: 8, forward: false) == 5)
        #expect(ListenChapter.step(t, from: 5.5, forward: false) == 0)
        #expect(ListenChapter.step(t, from: 0.5, forward: false) == 0)
    }

    @Test("配送の音声は、時刻対応と揃っているときだけ使う") func delivered() throws {
        #expect(chapter.delivered() == nil)
        let timing = FileManager.default.temporaryDirectory.appending(path: "rs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: timing) }
        try Data(#"{"chapter_id":"ch03","audio":"audio/ch03.m4a","segments":[{"seq":41,"idx":1,"t0":0,"t1":2.5},{"seq":42,"idx":0,"t0":3,"t1":4}]}"#.utf8).write(to: timing)
        var c = chapter
        c.content.timing = timing
        #expect(c.delivered() == nil)
        c.content.audio = URL(filePath: "/ch03.m4a")
        let (_, table) = try #require(c.delivered())
        #expect(table.cues.count == 2 && table.figures.first?.time == 2.5)
    }
}
