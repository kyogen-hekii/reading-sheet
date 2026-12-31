import RSFormat
import XCTest
@testable import RKBooks

/// Issue #1 のスパイク。SMB の代わりにローカルフォルダを使い、走査と読み取りの性質を確かめる。
final class LibrarySpikeTests: XCTestCase {
    private func label(_ state: BookLibrary.State) -> String {
        switch state {
        case .new: "new"
        case .current: "current"
        case .update: "update"
        case .receiving: "receiving"
        case .invalid: "invalid"
        }
    }

    /// 繰り返し走査しても状態が安定し、目録に載った大きな図を最後まで読める。
    /// 時間を測るスパイクなので、`RS_SPIKE=1` のときだけ走らせる。
    func testRepeatedScanAndLargeFigureReadOnLocalShare() throws {
        guard ProcessInfo.processInfo.environment["RS_SPIKE"] != nil else { throw XCTSkip("RS_SPIKE=1 で測る") }
        let vault = try Vault()
        let largeFigure = Data(repeating: 0xA5, count: 8 * 1024 * 1024)
        try largeFigure.write(to: vault.file("figures/f0004-1.png"))
        try vault.seal()

        let clock = ContinuousClock(), library = vault.library()
        let scanningNew = clock.measure {
            for round in 1...20 {
                XCTAssertEqual(label(library.state(of: "b0042")), "new", "走査 \(round) 回目")
            }
        }
        XCTAssertEqual(library.scan().deliveries.map { "\($0.bookID) \(label($0.state))" }, ["b0042 new"])
        print("新しい配送の走査 20 回（8MB の図を含む）:", scanningNew)

        let book = try library.importBook("b0042")
        var figure = Data(), figureHash = ""
        let readingFigure = try clock.measure {
            figure = try Data(contentsOf: vault.file("figures/f0004-1.png"), options: .mappedIfSafe)
            // mappedIfSafe では、開くだけでは中身を読まない。ハッシュまで測って読み切ったことにする。
            figureHash = Digest.sha256Hex(figure)
        }
        print("8MB の図の読み取りとハッシュ:", readingFigure)
        XCTAssertEqual(figure.count, largeFigure.count)
        XCTAssertEqual(figureHash, Digest.sha256Hex(largeFigure))

        let scanningCurrent = clock.measure {
            for round in 1...50 {
                XCTAssertEqual(label(library.state(of: "b0042")), "current", "取り込み後の走査 \(round) 回目")
            }
        }
        print("取り込み後の走査 50 回:", scanningCurrent)
    }

    /// 共有が消えても取り込み済みの本文は開け、共有が戻れば同じ配送をまた見つけられる。
    func testShareDisappearanceAndReturnOnLocalShare() throws {
        let vault = try Vault(), library = vault.library()
        try library.importBook("b0042")
        let before = try library.resolve("kocr://b0042/b/3-1").text

        let offline = vault.root.appending(path: "books.offline")
        try FileManager.default.moveItem(at: vault.books, to: offline)
        XCTAssertTrue(library.scan().isUnreachable, "共有に届かないことと、空の共有を分ける")
        XCTAssertEqual(try library.resolve("kocr://b0042/b/3-1").text, before, "本文の写しは共有が無くても読める")
        let figure = try library.resolve("kocr://b0042/fig/f0004-1").imageURL
        XCTAssertNotNil(figure)
        XCTAssertTrue(FileManager.default.fileExists(atPath: figure!.path), "図は取り込み時に端末内へ写す")
        XCTAssertFalse(figure!.path.hasPrefix(vault.books.path), "図は配送フォルダではなくキャッシュを指す")

        try FileManager.default.moveItem(at: offline, to: vault.books)
        XCTAssertEqual(library.scan().deliveries.map { "\($0.bookID) \(label($0.state))" }, ["b0042 current"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: vault.file("figures/f0004-1.png").path))
    }
}
