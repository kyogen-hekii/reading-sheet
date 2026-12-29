import Foundation
import RSFormat
import Testing

/// 20 種類すべてのブロックを 1 つずつ含む print.json
private let everyBlock = #"""
{"format":"rs-print/1","eid":"e-1","rid":"r-ch03","chapter_id":"ch03","sections":[
 {"sid":"s1","pattern":{"id":"pt-20261229-a1b2","rev":3},"head":{"num":"1","num_style":"boxed","text":"（飽和）蒸気圧"},"blocks":[
  {"bid":"b0","k":"title","text":"蒸気圧"},
  {"bid":"b1","k":"h","num":"⓪","num_style":"circled","text":"what"},
  {"bid":"b2","k":"p","smd":"…液体が蒸発できる圧力には[[box:限界]]がある。","src":["kocr://b0042/b/41-3"],"lineage":["pick:4f2a"],"quote":true},
  {"bid":"b3","k":"lead","sym":"➡","smd":"この限界圧力を[[box:飽和蒸気圧]]と言う。"},
  {"bid":"b4","k":"fig","ref":"obj:77c1","size":"M","side":"right","wrap":true},
  {"bid":"b5","k":"formula","tex":"p_v=\\frac{n_vRT}{V}","boxed":true},
  {"bid":"b6","k":"keep","ref":"obj:9d21"},
  {"bid":"b7","k":"figtable","cols":[{"bid":"b8","head":"小","fig":"kocr://b0042/fig/f0041-1"},{"bid":"b9","head":"大"}],
   "rows":[{"bid":"b10","head":"物質量","cells":["$n_1$","$n_2$"],"rel":["<"]}]},
  {"bid":"b11","k":"cases","items":[{"bid":"b12","label":"(1)","cond_smd":"条件","smd":"説明","result_smd":"結果"}]},
  {"bid":"b13","k":"strip","frames":[{"bid":"b14","label":"初","fig":"obj:1"}],"arrow":{"text":"加熱"},"after":[{"bid":"b15","k":"p","smd":"続き"}]},
  {"bid":"b16","k":"pair","left":{"bid":"b17","head":"前","fig":"obj:1"},"right":{"bid":"b18","fig":"obj:2"},"bracket_smd":"結論"},
  {"bid":"b19","k":"linked","a":{"bid":"b20","fig":"obj:1"},"b":{"bid":"b21","fig":"obj:2"},"link":{"kind":"dashed","label_smd":""}},
  {"bid":"b22","k":"callout","label":"ツボ","smd":"注意","leader_to":"b30"}]},
 {"sid":"s2","blocks":[
  {"bid":"b23","k":"ref","label":"参考","blocks":[{"bid":"b24","k":"p","smd":"証明"}]},
  {"bid":"b25","k":"steps","items":[{"bid":"b26","label":"①","smd":"式を立てる"}]},
  {"bid":"b27","k":"example","problem_smd":"【例題】…","key_marks":["27℃"],"solutions":[{"bid":"b28","label":"❶","blocks":[{"bid":"b29","k":"p","smd":"…"}]}]},
  {"bid":"b30","k":"list","items":[{"bid":"b31","smd":"利点"}]},
  {"bid":"b32","k":"space","h":48},
  {"bid":"b33","k":"figslot","w":200,"h":120,"hint":"比較図"},
  {"bid":"b34","k":"link","to":"rs://sheet/x/r/r-ch01/b/b1","smd":"第1章"}]}],
 "unused":["pick:aa31"]}
"""#

private let budgetText = #"{"format":"rs-budget/1","currency":"USD","per_ask":0.50,"per_region_job":3.00,"per_sheet_job":15.00,"per_day":20,"per_book":60,"per_month":150,"on_exceed":"confirm"}"#
private let routingText = #"{"format":"rs-routing/1","roles":{"ask":{"provider":"anthropic","model":"m","max_tokens":4000,"effort":"high","cache_ttl":"1h","tools":["search_book"]}},"fallbacks":{"ask":["n"]}}"#
private let deliveryText = #"{"format":"kocr-note/1","book_id":"b0042","delivery_version":3,"generated_at":"2026-12-30T08:10:00+09:00","kocr":{},"files":[{"path":"figures/f0041-1.png","sha256":"\#(String(repeating: "0a", count: 32))","bytes":183220}],"changes":{"since":2}}"#
private let bookText = #"{"format":"kocr-note/1","book_id":"b0042","title":"題","authors":["著者"],"source_type":"kindle_reflow","lang":"ja","capture":{"first_seq":1,"last_seq":312},"chapters":[{"chapter_id":"ch03","index":3,"title":"章","seq_start":38,"seq_end":64,"md":"chapters/ch03.md"}],"figures":[{"fig_id":"f0041-1","seq":41,"order":1,"chapter_id":"ch03","caption":"","file":"figures/f0041-1.png","w":1200,"h":800,"anchor":{"seq":41,"idx":3}}],"tts":{"figure":"skip"}}"#
private let patternText = #"""
{"format":"rs-pattern/1","id":"pt-20261229-a1b2","name":"場合分け＋各ケースの右図","level":"section","rev":3,"status":"active",
 "origin":{"kind":"handout","doc":"handout1-juku.pdf","page":3,"bbox":[40,210,610,700],"uri":"rs://origin/handout1-juku.pdf#page=3&bbox=40,210,610,700"},
 "description":"…","elements":["E7","E4"],"skeleton":"skeleton.json","example":"example.png",
 "when":{"book_types":[],"lap_kinds":["deepen","reharvest"],"signals":["…"],"note":""},"parents":[],"superseded_by":null,
 "changelog":[{"rev":1,"at":"2026-12-29T10:02:11+09:00","by":"user","reason":"初期在庫として登録"}]}
"""#

@Suite struct SchemaTests {
    @Test func 設計書の例が検証を通る() throws {
        #expect(Schema.validate(try json(everyBlock), kind: .print) == [])
        #expect(Schema.validate(try json(budgetText), kind: .budget) == [])
        #expect(Schema.validate(try json(routingText), kind: .routing) == [])
        #expect(Schema.validate(try json(deliveryText), kind: .delivery) == [])
        #expect(Schema.validate(try json(bookText), kind: .book) == [])
        #expect(Schema.validate(try json(patternText), kind: .pattern) == [])
        #expect(Schema.validate(try json(OpsTests.designAsk), kind: .op) == [])
    }

    @Test func 二十種類すべてを見本に含む() throws {
        func kinds(_ value: JSONValue) -> Set<String> {
            switch value {
            case .array(let items): return items.reduce(into: []) { $0.formUnion(kinds($1)) }
            case .object(let o): return o.members.reduce(into: Set([o["k"]?.stringValue].compactMap { $0 })) { $0.formUnion(kinds($1.value)) }
            default: return []
            }
        }
        #expect(kinds(try json(everyBlock)["sections"]!).count == 20)
    }

    /// 見本の一部を書き換えると、その場所が指摘される。
    @Test(arguments: [
        (#""k":"title","text":"蒸気圧""#, #""k":"title""#, "sections[0].blocks[0].text"),
        (#""k":"title""#, #""k":"headline""#, "sections[0].blocks[0].k"),
        (#""sym":"➡""#, #""sym":"→""#, "sections[0].blocks[3].sym"),
        (#""size":"M""#, #""size":"XL""#, "sections[0].blocks[4].size"),
        (#""bid":"b31""#, #""bid":"b2""#, "sections[1].blocks[3].items[0].bid"),
        (#""src":["kocr://b0042/b/41-3"]"#, #""src":[]"#, "sections[0].blocks[2].src"),
        (#""smd":"この限界"#, #""quote":true,"smd":"この限界"#, "sections[0].blocks[3].src"),
        (#""bid":"b5","k":"formula""#, #""bid":"b5","src":["kocr://b/b/1-1"],"quote":true,"k":"formula""#, "sections[0].blocks[5].quote"),
        (#""cells":["$n_1$","$n_2$"]"#, #""cells":["$n_1$"]"#, "sections[0].blocks[7].rows[0].cells"),
        (#""rel":["<"]"#, #""rel":["<","<"]"#, "sections[0].blocks[7].rows[0].rel"),
        (#""leader_to":"b30""#, #""leader_to":"b99""#, "sections[0].blocks[12].leader_to"),
        (#""k":"p","smd":"証明""#, #""k":"p""#, "sections[1].blocks[0].blocks[0].smd"),
        (#""blocks":[{"bid":"b29","k":"p","smd":"…"}]"#, #""blocks":[{"bid":"b29"}]"#, "sections[1].blocks[2].solutions[0].blocks[0].k"),
        (#""ref":"obj:9d21""#, #""ref":"9d21""#, "sections[0].blocks[6].ref"),
        (#""sid":"s2""#, #""sid":"s1""#, "sections[1].sid"),
    ])
    func 印刷層の誤りを見つける(_ from: String, _ to: String, _ path: String) throws {
        #expect(everyBlock.contains(from))
        let issues = Schema.validate(try json(everyBlock.replacingOccurrences(of: from, with: to)), kind: .print)
        #expect(issues.map(\.path) == [path])
    }

    @Test(arguments: [
        (SchemaKind.budget, budgetText, #""per_region_job":3.00,"#, "", "per_region_job"),
        (.budget, budgetText, #""per_day":20"#, #""per_day":-1"#, "per_day"),
        (.routing, routingText, #""effort":"high""#, #""effort":"huge""#, "roles.ask.effort"),
        (.delivery, deliveryText, "figures/f0041-1.png", "../../etc/passwd", "files[0].path"),
        (.delivery, deliveryText, "0a0a", "xyz!", "files[0].sha256"),
        (.book, bookText, #""chapter_id":"ch03","index""#, #""index""#, "chapters[0].chapter_id"),
        (.pattern, patternText, #""page":3,"#, "", "origin.page"),
        (.pattern, patternText, "pt-20261229-a1b2", "C06", "id"),
        (.op, OpsTests.designInk, #""hlc":"2026"#, #""hlc":"26"#, "hlc"),
        (.op, OpsTests.designInk, #""r":[34,39]"#, #""r":[39,34]"#, "anchor.r"),
        (.op, OpsTests.designInk, "k3x9.58", "k3x9", "id"),
    ])
    func ほかの形式の誤りを見つける(_ kind: SchemaKind, _ text: String, _ from: String, _ to: String, _ path: String) throws {
        let changed = text.replacingOccurrences(of: from, with: to)
        #expect(changed != text)
        #expect(Schema.validate(try json(changed), kind: kind).contains { $0.path == path })
    }

    @Test func 知らないopは警告で知らないフィールドは問題にしない() throws {
        let unknown = OpsTests.designInk.replacingOccurrences(of: "ink.add", with: "ink.sparkle")
        #expect(Schema.validate(try json(unknown), kind: .op).map(\.severity) == [.warning])
        let extra = budgetText.replacingOccurrences(of: #""currency""#, with: #""memo":"x","currency""#)
        #expect(Schema.validate(try json(extra), kind: .budget) == [])
        #expect(Schema.validate(Data("{".utf8), kind: .budget).count == 1)
    }
}
