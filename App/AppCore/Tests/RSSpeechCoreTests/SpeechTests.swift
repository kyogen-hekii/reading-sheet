import Foundation
import RSFormat
import Testing

@testable import RSSpeechCore

private func key(_ s: Int, _ i: Int) -> SpeechSegment.Key { .init(seq: s, idx: i) }

@Suite struct 読み上げの文 {
    @Test func 記号を落とし_ルビは読みを_式は式と読む() {
        #expect(SpeechScript.plain("液体には[[box:限界]]が**ある**。[^kocr://b/b/1-2]") == "液体には限界がある。")
        #expect(SpeechScript.plain("｜飽和《ほうわ》した蒸気《じょうき》") == "ほうわしたじょうき")
        #expect(SpeechScript.plain("圧力は$p_v=\\frac{nRT}{V}$となる") == "圧力は式となる")
        #expect(SpeechScript.plain("{{v:ここが[[box:ツボ]]！}}〔判読不能〕続き") == "ここがツボ！続き")
        #expect(SpeechScript.plain("値段は\\$5、\\[[箱]]") == "値段は$5、[[箱]]")
        // 閉じていない記号でも止まらない
        #expect(SpeechScript.plain("[[box:開いた $x 《") == "[[box:開いた $x 《")
    }
    @Test func 図と表と式は読まず_注は章末に読む() {
        let blocks: [SpeechBlock] = [
            .init(key: key(1, 0), type: "heading", text: "蒸気圧"), .init(key: key(1, 1), type: "note", text: "注の文"), .init(key: key(1, 2), type: "figure", text: "図1"),
            .init(key: key(1, 3), type: "table", text: "a|b"), .init(key: key(1, 4), type: "text", text: "本文。"), .init(key: key(1, 5), type: "text", text: "……"), .init(key: key(1, 6), type: "toc", text: "目次"),
        ]
        #expect(SpeechScript.chapter(blocks).map(\.key) == [key(1, 0), key(1, 4), key(1, 1)])
        #expect(SpeechScript.chapter(blocks, figures: .caption, notes: .skip).map(\.spoken) == ["蒸気圧", "図1", "本文。"])
    }
    @Test func 答えは文ごとに分ける() {
        #expect(SpeechScript.answer("一つ目。二つ目！\n三つ目").map(\.spoken) == ["一つ目。", "二つ目！", "三つ目"])
    }
    @Test func ヒントは拾いが先で_重なりを除いて100語まで() {
        let hints = SpeechHints.make(picks: ["蒸気圧", "蒸気圧", "式", "｜分圧《ぶんあつ》"], headings: (0..<200).map { "見出し\($0)" })
        #expect(hints.count == 100 && hints[0] == "蒸気圧" && hints[1] == "ぶんあつ")
    }
}

@Suite struct 時刻の対応 {
    private var table: CueTable {
        CueTable(chapterID: "ch03", audio: "ch03.m4a", cues: [.init(key: key(1, 0), start: 0, end: 5), .init(key: key(1, 1), start: 5.3, end: 20), .init(key: key(1, 4), start: 20.3, end: 60)],
                 figures: [.init(figure: "f1", key: key(1, 2)), .init(figure: "f0", key: key(0, 9)), .init(figure: "f2", key: key(1, 4))])
    }
    @Test func 今の区間() {
        #expect(table.cue(at: -1)?.key == key(1, 0) && table.cue(at: 5.1)?.key == key(1, 0) && table.cue(at: 5.3)?.key == key(1, 1) && table.cue(at: 999)?.key == key(1, 4))
        #expect(CueTable(chapterID: "", audio: "", cues: []).cue(at: 3) == nil)
    }
    @Test func 図は_その位置の前を読み終えたときに出す() {
        #expect(table.figures.map(\.figure) == ["f0", "f1", "f2"] && table.figures.map(\.time) == [0, 20, 20.3])
        #expect(table.figures(after: 19, through: 20.1) == ["f1"])
    }
    @Test func timingの往復() throws {
        let again = try CueTable(json: JSONValue(parsing: table.json.serialized()))
        #expect(again.cues == table.cues && again.chapterID == "ch03")
        #expect(throws: CueError.malformed) { try CueTable(json: ["chapter_id": "x"]) }
    }
    @Test func 書き出した長さから作る() {
        var b = CueBuilder()
        b.add(.init(key: key(1, 0), spoken: "a", pause: 0.5), seconds: 2)
        b.add(.init(spoken: "図があります", pause: 0.25), seconds: 1)
        b.add(.init(key: key(1, 2), spoken: "b"), seconds: 3)
        #expect(b.cues.map(\.start) == [0, 3.75] && b.cues.map(\.end) == [2, 6.75])
    }
}

@Suite struct 再生の状態 {
    private func model() -> PlayerModel {
        PlayerModel(table: CueTable(chapterID: "c", audio: "a", cues: (0..<10).map { .init(key: key(1, $0), start: Double($0) * 10, end: Double($0) * 10 + 9) }, figures: [.init(figure: "f", key: key(1, 3))]), duration: 100)
    }
    @Test func 章の初めから終わりまで_合図は1回ずつ() {
        var m = model(), log = m.play()
        for t in stride(from: 0.0, through: 100, by: 0.25) { log += m.advance(to: t) }
        log += m.finish()
        #expect(log.first == .started && log.last == .ended && m.state == .chapterEnded)
        #expect(log.count { $0 == .nearEnd } == 1 && log.count { $0 == .figure("f") } == 1 && log.count { if case .cue = $0 { true } else { false } } == 10)
        #expect(m.finish().isEmpty && m.advance(to: 5).isEmpty)
    }
    @Test func 一時停止の再開では_始まりを出し直さない() {
        var m = model()
        #expect(m.play() == [.started]); m.pause(); #expect(m.play().isEmpty)
        _ = m.finish(); #expect(m.play() == [.started] && m.time == 0)
    }
    @Test func 短い章でも章末の合図は出る() {
        var m = PlayerModel(table: CueTable(chapterID: "c", audio: "a", cues: [.init(key: key(1, 0), start: 0, end: 3)]))
        _ = m.play(); #expect(m.finish() == [.nearEnd, .ended])
    }
    @Test func 拾う対象は今の区間と図() {
        var m = model(); _ = m.play(); _ = m.advance(to: 45)
        #expect(m.currentKey == key(1, 4) && m.currentFigure == "f")
        m.seek(to: 5); #expect(m.currentKey == key(1, 0) && m.currentFigure == nil)
    }
}

@Suite struct 話し終わり {
    @Test func 話した後の無音で終わる() {
        var d = EndpointDetector(), result = EndpointDetector.Decision.waiting, t = 0.0
        func run(_ seconds: Double, _ level: Double, text: Bool = false) { let end = t + seconds; while t < end { result = d.update(level: level, heardText: text, time: t); t += 0.05 } }
        run(1, -60); #expect(result == .waiting)
        run(2, -20, text: true); #expect(result == .speaking)
        run(1, -60); #expect(result == .speaking)  // 息つぎ
        run(1, -20); run(1.3, -60); #expect(result == .ended)
    }
    @Test func うるさい場所でも_文字が増えなければ終わる() {
        var d = EndpointDetector(), result = EndpointDetector.Decision.waiting, t = 0.0
        while t < 30 { result = d.update(level: -30, heardText: t < 2, time: t); t += 0.05; if result == .ended { break } }
        #expect(result == .ended && t < 30)
    }
    @Test func 何も話さなければあきらめる() {
        var d = EndpointDetector(), result = EndpointDetector.Decision.waiting
        for n in 0..<200 { result = d.update(level: -60, heardText: false, time: Double(n) * 0.05) }
        #expect(result == .nothingHeard)
    }
}
