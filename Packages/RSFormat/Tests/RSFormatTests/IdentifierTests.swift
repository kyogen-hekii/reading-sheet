import Foundation
import RSFormat
import Testing

@Suite struct HLCTests {
    @Test func 文字列の形() throws {
        let text = "2026-12-30T00:15:41.212Z~0003~ipad-3fa1c2d0"
        let time = try #require(HLCTime(text))
        #expect(time.description == text)
        #expect(time.counter == 3)
        #expect(time.device == "ipad-3fa1c2d0")
        #expect(time.wallMS == 1_798_589_741_212)
    }

    @Test(arguments: [
        "", "2026-12-30T00:15:41.212Z~3~x", "2026-13-30T00:15:41.212Z~0003~x", "2026-02-30T00:15:41.212Z~0003~x",
        "2026-12-30T00:15:41Z~0003~ipad-3fa1c2d0", "2026-12-30T00:15:41.212Z~0003~", "2026-12-30T00:15:41.212Z~0003~a~b",
    ])
    func 違う形を受け付けない(_ text: String) { #expect(HLCTime(text) == nil) }

    @Test func 値の大小は文字列の辞書順と一致する() {
        var rng = SeededRandom(1)
        let times = (0..<400).map { _ in
            HLCTime(
                wallMS: 1_767_000_000_000 + Int64.random(in: 0...3, using: &rng), counter: Int.random(in: 0...12, using: &rng),
                device: ["ipad-1", "ipad-10", "win-pro3-1"].randomElement(using: &rng)!)
        }
        #expect(times.sorted().map(\.description) == times.map(\.description).sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) })
    }

    @Test func 時計が戻っても止まっても単調に増える() {
        let clock = FakeClock()
        let hlc = HLC(device: "ipad-1", now: { clock.ms })
        var previous = hlc.next()
        for step in 0..<25_000 {
            if step == 10 { clock.ms -= 60_000 }
            let next = hlc.next()
            #expect(previous < next)
            previous = next
        }
        // 1 万回を超えたので、ミリ秒の側が進んでいる。
        #expect(previous.wallMS == clock.ms + 60_000 + 2)
    }

    @Test func 受け取った時刻より後になる() {
        let clock = FakeClock()
        let hlc = HLC(device: "ipad-1", now: { clock.ms })
        let remote = HLCTime(wallMS: clock.ms + 5000, counter: 7, device: "win-1")
        hlc.observe(remote)
        #expect(remote < hlc.next())
        #expect(HLC(device: "ipad-1", last: remote, now: { clock.ms }).next() > remote)
    }
}

@Suite struct IdentifierTests {
    @Test func ハッシュの既知の値() {
        #expect(Digest.sha256Hex(Data()) == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(Digest.sha256Hex(Data("abc".utf8)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(Digest.hex(Digest.sha1(Data("abc".utf8))) == "a9993e364706816aba3e25717850c26c9cd0d89d")
        // 詰め物が次のブロックにはみ出す長さ
        #expect(Digest.sha256Hex(Data(repeating: 0x61, count: 1_000_000)) == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
        #expect(Digest.sha256Hex(Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)) == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    @Test func シートのIDは本から決まる() {
        // Python の uuid.uuid5(NAMESPACE_DNS, "python.org") と同じ
        let dns = UUID(uuidString: "6ba7b810-9dad-11d1-80b4-00c04fd430c8")!
        #expect(RSID.uuidV5(namespace: dns, name: "python.org").rsString == "886313e1-3b8a-5372-9b90-0c9aee199e5d")
        #expect(RSID.sheet(bookID: "b0042") == RSID.sheet(bookID: "b0042"))
        #expect(RSID.sheet(bookID: "b0042") != RSID.sheet(bookID: "b0043"))
    }

    /// 正式値（DESIGN.md §13 U-31）。落ちたら、試験ではなく定数の方を戻すこと。変えると全シート ID が変わる。
    @Test func シートIDの名前空間は変えない() {
        #expect(RSID.namespace.rsString == "6ee32fc4-42a7-5ecc-ba10-658dbdeea3d1")
        #expect(RSID.namespace == RSID.uuidV5(namespace: UUID(uuidString: "6ba7b811-9dad-11d1-80b4-00c04fd430c8")!, name: "rs://"))
        // Python の uuid.uuid5(名前空間, "sheet:b0042") と同じ
        #expect(RSID.sheet(bookID: "b0042").rsString == "5546a631-49d9-5c5e-b9e1-7a3b5eb6e2d5")
    }

    @Test func 時刻付きのID() {
        let date = Date(timeIntervalSince1970: 1_798_589_523)
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        #expect(RSID.session(at: date, timeZone: tokyo).hasPrefix("20261230T091203-"))
        #expect(RSID.edition(region: "r-ch03", at: date, timeZone: tokyo).hasPrefix("e-20261230-091203-ch03-"))
        #expect(RSID.dated("fb", at: date, timeZone: tokyo).hasPrefix("fb-20261230-"))
        #expect(Timestamp.local(date, timeZone: tokyo) == "2026-12-30T09:12:03+09:00")
        #expect(Timestamp.parse("2026-12-30T09:12:03+09:00") == 1_798_589_523_000)
        #expect(Timestamp.parse("2026-12-30T00:12:03Z") == 1_798_589_523_000)
        #expect(Timestamp.parse("2026-12-30 09:12:03") == nil)
    }

    @Test func グループとopのID() throws {
        let g = try #require(ScopedID("ipad-3fa1c2d0.20261230T091203-k3x9.g21"))
        #expect(g.kind == .userGroup && g.number == 21 && g.segment == "ipad-3fa1c2d0/20261230T091203-k3x9")
        #expect(ScopedID("ipad-1.s.a3")?.kind == .automaticGroup)
        #expect(ScopedID("ipad-1.s.57")?.string == "ipad-1.s.57")
        for bad in ["", "a.b", "a.b.g", "a.b.x3", ".b.3", "a..3"] { #expect(ScopedID(bad) == nil) }
    }

    @Test func UUIDは小文字で書き大文字も読む() {
        let id = UUID()
        #expect(UUID(rsString: id.rsString) == id)
        #expect(UUID(rsString: id.uuidString) == id)
        #expect(id.rsString == id.uuidString.lowercased())
        for bad in ["", "0b6c", id.rsString + "0", id.rsString.replacingOccurrences(of: "-", with: "0")] {
            #expect(UUID(rsString: bad) == nil)
        }
    }

    @Test func 分数インデックスはいつでも間に作れる() throws {
        #expect(FractionalIndex.between(nil, nil) == "a0")
        #expect(FractionalIndex.between("a0", nil) == "a1")
        #expect(FractionalIndex.between("a0", "a1") == "a0V")
        #expect(FractionalIndex.between(nil, "a0") == "Zz")
        #expect(FractionalIndex.between("a1", "a0") == nil)
        #expect(FractionalIndex.between("a0", "a0") == nil)
        #expect(FractionalIndex.between("a00", nil) == nil)

        var rng = SeededRandom(7)
        var keys = [try #require(FractionalIndex.between(nil, nil))]
        for _ in 0..<3000 {
            let i = Int.random(in: 0...keys.count, using: &rng)
            let key = try #require(FractionalIndex.between(i == 0 ? nil : keys[i - 1], i == keys.count ? nil : keys[i]))
            #expect(FractionalIndex.isValid(key))
            keys.insert(key, at: i)
        }
        // 同じ場所に入れ続けても順番が保たれる
        for _ in 0..<200 { keys.insert(try #require(FractionalIndex.between(keys[0], keys[1])), at: 1) }
        #expect(zip(keys, keys.dropFirst()).allSatisfy { $0.utf8.lexicographicallyPrecedes($1.utf8) })
    }
}
