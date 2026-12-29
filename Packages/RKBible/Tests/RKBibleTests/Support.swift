import Foundation
import RKTypeset
import RSLLM
import RSLLMTestSupport
import enum RSFormat.Digest
import enum RSFormat.JSONValue
@testable import RKBible

let day = Date(timeIntervalSince1970: 1_798_855_200)  // 2027-01-02T11:00:00+09:00
let tokyo = TimeZone(identifier: "Asia/Tokyo")!
let ipad = "ipad-3fa1c2d0"

/// 呼ぶたびに 1 秒進む時計。
final class Ticking: @unchecked Sendable {
    private let lock = NSLock()
    private var t = day
    var next: Date { lock.withLock { t += 1; return t } }
}

/// 初期在庫 20 件を登録済みにする。登録の操作は画面と一緒に作る（§7.3）ので、登録した後のファイルを直に置く。
func registerInventory(_ files: any SystemFiles) async throws {
    for e in try PatternCollection.initialInventory().0.entries {
        let id = e.pattern.id
        guard try await files.read(BiblePath.pattern(id, "pattern.json")) == nil else { continue }
        try await files.write(BiblePath.revision(id, e.pattern.rev), Revision(e).encoded(), expectedHash: nil)
        try await files.write(BiblePath.pattern(id, e.pattern.skeleton), RSJSON.encode(e.skeleton, pretty: true), expectedHash: nil)
        try await files.write(BiblePath.pattern(id, "pattern.json"), PatternJSON.encode(e.pattern), expectedHash: nil)
    }
}

/// - Parameter registered: 初期在庫を登録済みにしておくか。偽なら、アプリが初めて置いたまま（候補）
func makeBible(_ files: any SystemFiles, device: String = ipad, install: Bool = true, registered: Bool = true) async throws -> Bible {
    let clock = Ticking()
    if install, registered { try await registerInventory(files) }
    let b = Bible(files: files, device: device, timeZone: tokyo) { clock.next }
    if install { try await b.installDefaults() } else { try await b.load() }
    return b
}

/// 節 s1 が C06（場合分け＋各ケースの右図）で組まれた版。
let c06 = "pt-20261229-0c06"
func sampleDoc(eid: String = "e-1") -> PrintDoc {
    PrintDoc(eid: eid, rid: "r-ch03", chapterID: "ch03", sections: [
        Section(sid: "s1", pattern: PatternRef(id: c06, rev: 1), head: Head(num: "1", style: .boxed, text: "蒸気圧"), blocks: [
            Block(Meta("b1", src: ["kocr://b0042/b/1-0"], lineage: ["b9", "pick:p1"]), .p(smd: "圧力には限界がある。")),
            Block(Meta("b2"), .cases([
                CaseItem(Meta("b3"), label: "(1)", cond: "残らない", smd: "不飽和", fig: "kocr://b0042/fig/f1", result: nil),
                CaseItem(Meta("b4"), label: "(2)", cond: "残る", smd: "飽和", fig: nil, result: "$p=p_v$"),
            ])),
            Block(Meta("b5"), .fig(Fig(ref: "kocr://b0042/fig/f2", size: .M, caption: "三重点"))),
        ]),
        Section(sid: "s2", blocks: [Block(Meta("b6"), .keep(ref: "obj:q1")), Block(Meta("b7"), .list([ListItem(Meta("b8"), smd: "一つ目")]))]),
    ])
}

/// 書く直前に、ほかの端末の変更を 1 回だけ割り込ませる。
actor Interrupting: SystemFiles {
    let base: MemoryFiles
    private var interruptions: [(path: String, change: @Sendable (Data) throws -> Data)]
    init(_ base: MemoryFiles, _ interruptions: [(path: String, change: @Sendable (Data) throws -> Data)]) { self.base = base; self.interruptions = interruptions }
    func read(_ path: String) async throws -> Data? { await base.read(path) }
    func write(_ path: String, _ data: Data, expectedHash: String?) async throws {
        if let i = interruptions.firstIndex(where: { $0.path == path }) {
            let change = interruptions.remove(at: i).change
            await base.set(path, try change(base.read(path)!))
        }
        try await base.write(path, data, expectedHash: expectedHash)
    }
    func append(_ path: String, _ data: Data) async throws { await base.append(path, data) }
    func list(_ path: String) async throws -> [String] { await base.list(path) }
}
