import Foundation
import RSFormat
import Testing

@testable import RKSheet

@Suite("スレッドの区切り") struct ThreadTests {
    private let a = UUID(), b = UUID(), c = UUID()
    private let target = [at("11-1")]

    @Test func 同じ対象に二分以内なら同じスレッドで違えば前を区切る() {
        var t = ThreadTracker()
        let first = t.ask(card: a, targets: target, rid: "r-ch01", at: 0)
        #expect(first.thread.hasPrefix("th-"))
        #expect(first.closed.isEmpty)
        t.answered(thread: first.thread, at: 10 * second)
        // 最後の答えから数える
        let second_ = t.ask(card: b, targets: target, rid: "r-ch01", at: 130 * second)
        #expect(second_.thread == first.thread)
        let other = t.ask(card: c, targets: [at("11-2")], rid: "r-ch01", at: 131 * second)
        #expect(other.thread != first.thread)
        #expect(other.closed == [.init(thread: first.thread, rid: "r-ch01")])
    }

    @Test func 二分を過ぎれば同じ対象でも別のスレッド() {
        var t = ThreadTracker()
        let first = t.ask(card: a, targets: target, rid: "r-ch01", at: 0)
        t.answered(thread: first.thread, at: second)
        let next = t.ask(card: b, targets: target, rid: "r-ch01", at: 122 * second)
        #expect(next.thread != first.thread)
        #expect(next.closed.map(\.thread) == [first.thread])
    }

    @Test func 答えから九十秒で区切り答えを待つ間は区切らない() {
        var t = ThreadTracker()
        let thread = t.ask(card: a, targets: target, rid: "r-ch01", at: 0).thread
        #expect(t.nextCheck == nil)
        #expect(t.tick(at: hour).isEmpty)
        #expect(t.closeAll().isEmpty)
        t.answered(thread: thread, at: hour)
        #expect(t.nextCheck == hour + 90 * second)
        #expect(t.tick(at: hour + 89 * second).isEmpty)
        #expect(t.tick(at: hour + 90 * second) == [.init(thread: thread, rid: "r-ch01")])
        #expect(t.tick(at: hour + 91 * second).isEmpty)
    }

    @Test func カードを選んでいる間は区切らず離してから数え直す() {
        var t = ThreadTracker()
        let thread = t.ask(card: a, targets: target, rid: "r-ch01", at: 0).thread
        t.answered(thread: thread, at: 0)
        t.select(a, at: 10 * second)
        #expect(t.tick(at: 500 * second).isEmpty)
        #expect(t.nextCheck == nil)
        t.select(nil, at: 500 * second)
        #expect(t.tick(at: 589 * second).isEmpty)
        #expect(t.tick(at: 590 * second).map(\.thread) == [thread])
    }

    @Test func 続けて問えば数え直し区切った後でも開き直す() {
        var t = ThreadTracker()
        let thread = t.ask(card: a, targets: target, rid: "r-ch01", at: 0).thread
        t.answered(thread: thread, at: 0)
        #expect(t.followUp(card: a, thread: thread, targets: target, rid: "r-ch01", at: 80 * second).isEmpty)
        #expect(t.tick(at: 200 * second).isEmpty)
        t.answered(thread: thread, at: 200 * second)
        #expect(t.closeAll().map(\.thread) == [thread])
        #expect(t.followUp(card: a, thread: thread, targets: target, rid: "r-ch01", at: 300 * second).isEmpty)
        #expect(t.close(thread: thread).map(\.thread) == [thread])
        #expect(t.close(thread: thread).isEmpty)
    }

    @Test func 起動したときに終わっていたスレッドを拾い直す() {
        let desk = Desk()
        desk.card([at("11-1")], thread: "th-done")
        desk.card([at("11-1")], kind: "concl", thread: "th-done")
        desk.card([at("11-1")], thread: "th-known")
        let waiting = desk.card([at("11-1")], thread: "th-waiting")
        desk.set(waiting, ["props.turns.2": ["q": ["text": "続き"], "a": ["smd": "", "state": "queued"]]])
        desk.card([at("11-1")], thread: "th-left")
        desk.card([at("21-1")], in: "r-ch02", thread: "th-left")
        desk.card([at("11-1")])
        #expect(ThreadTracker.unsettled(in: desk.model, settled: ["th-known"]) == [.init(thread: "th-left", rid: "r-ch02")])
    }
}
