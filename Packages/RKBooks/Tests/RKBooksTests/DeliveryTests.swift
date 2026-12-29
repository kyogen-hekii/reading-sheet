import RSFormat
import XCTest
@testable import RKBooks

final class DeliveryTests: XCTestCase {
    /// `delivery-cases.json` は notectl の試験と共用する。同じ配送に、両方が同じ判定と理由を返すことを確かめるためである。
    func testSharedCases() throws {
        let cases = try XCTUnwrap(try JSONValue(parsing: Data(contentsOf: fixtures.appending(path: "delivery-cases.json"))).arrayValue)
        XCTAssertGreaterThan(cases.count, 40)
        var covered: Set<String> = []
        for item in cases {
            let name = item["name"]!.stringValue!
            let vault = try Vault()
            for step in item["do"]!.arrayValue! { try apply(step, to: vault) }
            if item["seal"]!.boolValue! { try vault.seal() }
            let report = DeliveryValidator.validate(vault.folder)
            let expected = item["problems"]!.arrayValue!.map { $0.stringValue! }
            XCTAssertEqual(report.problems.map(\.brief).sorted(), expected.sorted(), name)
            XCTAssertEqual(report.status.rawValue, item["status"]!.stringValue!, name)
            covered.formUnion(report.problems.map(\.check.rawValue))
        }
        XCTAssertEqual(DeliveryProblem.Check.allCases.map(\.rawValue).filter { !covered.contains($0) }, [], "どの検査にも、落ちる例がある")
    }

    private func apply(_ step: JSONValue, to vault: Vault) throws {
        let path = step["path"]?.stringValue ?? "", at = step["at"]?.stringValue?.components(separatedBy: ".") ?? []
        switch step["do"]!.stringValue! {
        case "delete": try FileManager.default.removeItem(at: vault.file(path))
        case "write": try vault.write(path, step["text"]!.stringValue!)
        case "append_text": try vault.write(path, String(decoding: try Data(contentsOf: vault.file(path)), as: UTF8.self) + step["text"]!.stringValue!)
        case "set": try vault.edit(path) { $0.set(at, step["value"]!) }
        case "unset": try vault.edit(path) { $0.set(at, nil) }
        case "append": try vault.edit(path) { json in json.set(at + [String(json[at[0]]!.arrayValue!.count)], step["value"]!) }
        case "line": try vault.editLine(step["n"]!.intValue!, rehash: step["rehash"]?.boolValue ?? false) { $0.set(at, step["value"]!) }
        case let other: XCTFail("知らない手順: \(other)")
        }
    }

    func testReportCarriesTheReasonAsData() throws {
        let vault = try Vault()
        try vault.write("chapters/ch02.md", "途中")
        try vault.write("audio/ch01.m4a", "NOT a real m4a; only the hash is checked\n")
        let report = DeliveryValidator.validate(vault.folder)
        XCTAssertEqual(report.hashMismatch, ["chapters/ch02.md", "audio/ch01.m4a"])
        XCTAssertEqual(report.missing, [])
        let size = try XCTUnwrap(report.problems.first { $0.check == .fileSize })
        XCTAssertEqual(size.actual, "6"); XCTAssertEqual(size.expected, "29")
        let hash = try XCTUnwrap(report.problems.first { $0.check == .fileHash })
        XCTAssertEqual(hash.expected, report.manifest?.file("audio/ch01.m4a")?.sha256)
        XCTAssertNotEqual(hash.actual, hash.expected)
        let json = report.json
        XCTAssertEqual(json["status"]?.stringValue, "invalid")
        XCTAssertEqual(json["problems"]?.arrayValue?.first?["check"]?.stringValue, "file.size")
        XCTAssertEqual(json["problems"]?.arrayValue?.first?["file"]?.stringValue, "chapters/ch02.md")
    }

    func testManyProblemsAreCut() throws {
        let vault = try Vault()
        try vault.write("blocks.jsonl", String(repeating: "x\n", count: 500))
        try vault.seal()
        let report = DeliveryValidator.validate(vault.folder)
        XCTAssertEqual(report.problems.filter { $0.check == .blockJSON }.count, 20)
        XCTAssertEqual(report.omitted, 480)
    }

    /// P4（前面に出てから 2 秒以内）の目安。`RS_BENCH=1` のときだけ、最適化ビルドで測る。
    func testBench() throws {
        guard ProcessInfo.processInfo.environment["RS_BENCH"] != nil else { throw XCTSkip("RS_BENCH=1 で測る") }
        let vault = try Vault()
        // 1.5MB の本文と、100MB の図・音声
        var lines = "", files: [JSONValue] = [], n = 0
        for seq in 10..<310 {
            for idx in 0..<17 {
                let text = "密閉した容器の中で、液体が蒸発できる圧力には限界がある。\(seq)-\(idx) " + String(repeating: "飽和蒸気圧", count: 5)
                lines += "{\"seq\":\(seq),\"idx\":\(idx),\"type\":\"p\",\"chapter_id\":\"ch02\",\"text\":\"\(text)\",\"sha256\":\"\(Digest.sha256Hex(Data(text.utf8)))\"}\n"
                n += 1
            }
        }
        try vault.write("blocks.jsonl", String(decoding: try Data(contentsOf: vault.file("blocks.jsonl")), as: UTF8.self) + lines)
        try vault.edit("book.json") { $0.set(["chapters", "1", "seq_end"], 400); $0.set(["capture", "last_seq"], 400) }
        for i in 0..<100 {
            try Data(repeating: UInt8(i), count: 1_000_000).write(to: vault.file("pages/\(100 + i).webp"))
            files.append(["path": .string("pages/\(100 + i).webp"), "sha256": .string(String(repeating: "0", count: 64)), "bytes": 0])
        }
        try vault.edit("delivery.json") { $0.set(["files"], .array($0["files"]!.arrayValue! + files)) }
        try vault.seal()
        let clock = ContinuousClock()
        var report = DeliveryReport(manifest: nil, problems: [])
        print("検証（ブロック \(n) 件、100MB）:", clock.measure { report = DeliveryValidator.validate(vault.folder) }, report.status, report.problems.first.map { "\($0)" } ?? "")
        let library = vault.library()
        print("取り込み（検証と索引を含む）:", try clock.measure { try library.importBook("b0042") })
        print("変化が無いときの走査:", clock.measure { _ = library.scan() })
        print("キャッシュから開く:", clock.measure { _ = vault.library().book("b0042") })
    }
}
