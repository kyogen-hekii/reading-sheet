import Foundation
import RSFormat
import Testing

@Suite struct JSONTests {
    @Test func 往復してもキーの順番と数の種類が変わらない() throws {
        let text = #"{"z":1,"a":1.0,"b":[true,false,null,-0.5,1e-05],"c":{"日本":"語 \"引用\" \\ \n"},"n":-9223372036854775808}"#
        let value = try JSONValue(parsing: text)
        #expect(String(decoding: try value.serialized(), as: UTF8.self) == text)
        #expect(try JSONValue(parsing: value.prettyPrinted()) == value)
    }

    @Test func エスケープを読む() throws {
        #expect(try json(#""\u3042\ud83d\ude00\/\t""#).stringValue == "あ😀/\t")
        #expect(throws: JSONError.self) { try json(#""\ud83d""#) }
        #expect(throws: JSONError.self) { try json(#""\udc00\ud83d""#) }
    }

    @Test(arguments: ["", "{", "[1,]", "{\"a\":1,}", "01", "1.", "-", "tru", "\"a", "{\"a\" 1}", "1 2", "\"\u{01}\"", "nul", "1e", "1e999"])
    func 壊れた入力を受け付けない(_ text: String) {
        #expect(throws: JSONError.self) { try JSONValue(parsing: text) }
    }

    @Test func キーの重複と深すぎる入れ子を受け付けない() {
        #expect(throws: JSONError.duplicateKey(offset: 7, "a")) { try json(#"{"a":1,"a":2}"#) }
        let many = "{" + (0..<40).map { "\"k\($0)\":0" }.joined(separator: ",")
        #expect(throws: JSONError.self) { try json(many + ",\"k39\":1}") }
        #expect(throws: JSONError.self) { try json(String(repeating: "[", count: 100_000)) }
    }

    @Test func UTF8でないバイトを受け付けない() {
        #expect(throws: JSONError.self) { try JSONValue(parsing: Data([0x22, 0xFF, 0x22])) }
    }

    @Test func 無限大は書けない() {
        #expect(throws: JSONError.notFinite) { try JSONValue.double(.infinity).serialized() }
    }

    @Test func 比べるときは順番と数の表記を問わない() throws {
        #expect(try json(#"{"a":1,"b":2}"#) == json(#"{"b":2.0,"a":1}"#))
        #expect(try json(#"{"a":1}"#) != json(#"{"a":1,"b":null}"#))
    }
}
