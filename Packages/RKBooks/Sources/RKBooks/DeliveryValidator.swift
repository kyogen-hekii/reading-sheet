import Foundation
import RSFormat

/// 配送フォルダの検証（§8.2〜§8.4）。フォルダには何も書かない。
///
/// 段は 3 つで、前の段で落ちたら次へは進まない。合わないファイルの中身を調べても、意味のある理由は出ないためである。
/// 1. 目録 `delivery.json` の形
/// 2. ファイルが揃っていて、目録のハッシュと合うか。1 つでも届いていなければ、ハッシュは計算しない（揃うまでの走査を軽くする）
/// 3. 中身（book.json・blocks.jsonl・timing）が契約どおりで、互いの参照がつながるか
public enum DeliveryValidator {
    /// §3.4 の `RKBooks.validateDelivery(dir)`。
    public static func validate(_ directory: URL) -> DeliveryReport { check(directory).report }

    /// 検証に通った中身。取り込みは、検証したのと同じバイト列を使う（読み直すと、その間に同期で変わることがある）。
    struct Content {
        var manifestData: Data
        var bookData: Data
        var blocksData: Data
        var index: BookIndex
    }

    static func check(_ directory: URL) -> (report: DeliveryReport, content: Content?) {
        var run = Run(directory: directory)
        let content = run.start()
        return (run.report, content)
    }

    /// 同じ検査で並べる問題の数。壊れた blocks.jsonl で何千件も並べない。
    static let maxProblemsPerCheck = 20
}

private struct Run {
    let directory: URL
    var report = DeliveryReport(manifest: nil, problems: [])
    private var counts: [DeliveryProblem.Check: Int] = [:]

    init(directory: URL) { self.directory = directory }

    private mutating func add(_ problem: DeliveryProblem) {
        counts[problem.check, default: 0] += 1
        // 届いていないファイルは、画面の「受信中」と取り寄せに使うので全部を返す。
        if problem.severity != .waiting, counts[problem.check]! > DeliveryValidator.maxProblemsPerCheck {
            report.omitted += 1
        } else {
            report.problems.append(problem)
        }
    }

    private var hasProblems: Bool { report.status != .complete }

    mutating func start() -> DeliveryValidator.Content? {
        guard let manifestData = try? Data(contentsOf: url("delivery.json")) else {
            add(.init(.manifestExists, .waiting, file: "delivery.json", "目録がまだ無い"))
            return nil
        }
        guard let (manifest, json) = readManifest(manifestData) else { return nil }
        report.manifest = manifest
        checkManifest(manifest, json)
        findUnlisted(manifest)
        guard checkFiles(manifest) else { return nil }

        guard let bookData = try? Data(contentsOf: url("book.json")), let blocksData = try? Data(contentsOf: url("blocks.jsonl")),
            let book = readBook(bookData, manifest)
        else { return nil }
        let blocks = readBlocks(blocksData)
        checkChapters(book, manifest)
        // 読めない行があると、それを指しているだけの正しい参照まで「無い」ことになるので、参照は調べない。
        guard counts[.blockJSON] == nil, counts[.blockShape] == nil else { return nil }
        checkFigures(book, manifest, blocks)
        checkBlocks(blocks, book)
        checkChanges(json["changes"], manifest, book, blocks)
        checkTimings(book, blocks)
        guard report.status == .complete else { return nil }
        return .init(
            manifestData: manifestData, bookData: bookData, blocksData: blocksData,
            index: BookIndex(directory: directory, manifest: manifest, book: book, blocks: blocks.map(\.block)))
    }

    private func url(_ path: String) -> URL { directory.appending(path: path) }

    // MARK: 1. 目録

    private mutating func readManifest(_ data: Data) -> (DeliveryManifest, JSONValue)? {
        let file = "delivery.json"
        let json: JSONValue
        do { json = try JSONValue(parsing: data) } catch {
            add(.init(.manifestJSON, file: file, "JSON として読めない: \(error)"))
            return nil
        }
        // 大版が違えば中身の意味も違うので、形の検査に進まない（§4.18）。
        let format = json["format"]?.stringValue
        guard format == DeliveryManifest.format else {
            add(.init(.manifestFormat, file: file, path: "format", expected: DeliveryManifest.format, actual: format, "知らない形式の版"))
            return nil
        }
        let issues = Schema.validate(json, kind: .delivery).filter { $0.severity == .error }
        for issue in issues { add(.init(.manifestShape, file: file, path: issue.path, issue.message)) }
        guard issues.isEmpty else { return nil }
        do { return (try DeliveryManifest(json: json), json) } catch {
            add(.init(.manifestShape, file: file, path: error.path, error.message))
            return nil
        }
    }

    private mutating func checkManifest(_ manifest: DeliveryManifest, _ json: JSONValue) {
        let file = "delivery.json"
        let folder = directory.standardizedFileURL.lastPathComponent
        if !KocrURI.isID(manifest.bookID) {
            add(.init(.manifestBookID, file: file, path: "book_id", actual: manifest.bookID, "book_id は英数字と - _ だけの 64 文字以内にする"))
        } else if manifest.bookID != folder {
            add(.init(.manifestBookID, file: file, path: "book_id", expected: folder, actual: manifest.bookID, "フォルダの名前と違う"))
        }
        var seen: Set<String> = ["delivery.json"]
        for (i, f) in manifest.files.enumerated() where !seen.insert(f.path).inserted {
            let reason = f.path == "delivery.json" ? "目録は自分自身を載せない" : "同じファイルが 2 度載っている"
            add(.init(.manifestDuplicate, file: file, path: "files[\(i)].path", actual: f.path, reason))
        }
        for name in ["book.json", "blocks.jsonl"] where manifest.file(name) == nil {
            add(.init(.manifestRequired, file: file, path: "files", expected: name, "必須のファイルが目録に無い"))
        }
        switch json["kocr"]?["gates"]?["G5"]?.stringValue {
        case "accepted": break
        case let other?:
            add(.init(.manifestGate, file: file, path: "kocr.gates.G5", expected: "accepted", actual: other, "最終受入を通っていない"))
        case nil:
            add(.init(.manifestGate, .warning, file: file, path: "kocr.gates.G5", expected: "accepted", "最終受入の記録が無い"))
        }
    }

    private mutating func checkChanges(_ json: JSONValue?, _ manifest: DeliveryManifest, _ book: BookManifest, _ blocks: [Line]) {
        guard let changes = json, !changes.isNull else { return }
        func warn(_ path: String, _ actual: String?, _ message: String) -> DeliveryProblem {
            .init(.manifestChanges, .warning, file: "delivery.json", path: "changes." + path, actual: actual, message)
        }
        if let since = changes["since"]?.intValue, since >= manifest.version {
            add(warn("since", String(since), "この配送の版（\(manifest.version)）より前でなければならない"))
        }
        let keys = Set(blocks.map(\.block.key.description)), figures = Set(book.figures.map(\.id))
        for (name, known) in [("blocks", keys), ("figures", figures)] {
            for (change, shouldExist) in [("added", true), ("modified", true), ("removed", false)] {
                for item in changes[name]?[change]?.arrayValue ?? [] {
                    let id = item.stringValue ?? ""
                    if known.contains(id) != shouldExist {
                        add(warn("\(name).\(change)", id, shouldExist ? "この配送に無い" : "消えたはずなのに、この配送にある"))
                    }
                }
            }
        }
    }

    // MARK: 2. ファイル

    private mutating func checkFiles(_ manifest: DeliveryManifest) -> Bool {
        let manager = FileManager.default
        var sizes: [Int?] = []
        for f in manifest.files {
            let attributes = try? manager.attributesOfItem(atPath: url(f.path).path)
            let isFile = attributes?[.type] as? FileAttributeType == .typeRegular
            sizes.append(isFile ? (attributes?[.size] as? NSNumber)?.intValue : nil)
            if sizes.last! == nil { add(.init(.fileExists, .waiting, file: f.path, "まだ届いていない")) }
        }
        guard !hasProblems else { return false }
        for (f, size) in zip(manifest.files, sizes) {
            if size != f.bytes {
                add(.init(.fileSize, file: f.path, expected: String(f.bytes), actual: size.map(String.init), "大きさが目録と違う"))
                continue
            }
            // 音声などの大きいファイルは、全部をメモリに載せずに読む。
            guard let data = try? Data(contentsOf: url(f.path), options: .mappedIfSafe) else {
                add(.init(.fileHash, file: f.path, expected: f.sha256, "読めない"))
                continue
            }
            let hash = Digest.sha256Hex(data)
            if hash != f.sha256 {
                add(.init(.fileHash, file: f.path, expected: f.sha256, actual: hash, "ハッシュが目録と違う"))
            }
        }
        return !hasProblems
    }

    private mutating func findUnlisted(_ manifest: DeliveryManifest) {
        let listed = Set(manifest.files.map(\.path)).union(["delivery.json"])
        // OS が勝手に置くもの
        let ignored: Set<String> = ["desktop.ini", "Thumbs.db"]
        var folders = [""]
        while let folder = folders.popLast() {
            let base = folder.isEmpty ? directory : url(folder)
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []).sorted() {
                guard !name.hasPrefix("."), !ignored.contains(name) else { continue }
                let path = folder.isEmpty ? name : folder + "/" + name
                var isDirectory: ObjCBool = false
                _ = FileManager.default.fileExists(atPath: url(path).path, isDirectory: &isDirectory)
                if isDirectory.boolValue {
                    folders.append(path)
                } else if !listed.contains(path) {
                    add(.init(.fileListed, .warning, file: path, "目録に無いファイル（使わない）"))
                }
            }
        }
    }

    // MARK: 3. 中身

    private mutating func readBook(_ data: Data, _ manifest: DeliveryManifest) -> BookManifest? {
        let file = "book.json"
        let json: JSONValue
        do { json = try JSONValue(parsing: data) } catch {
            add(.init(.bookJSON, file: file, "JSON として読めない: \(error)"))
            return nil
        }
        let issues = Schema.validate(json, kind: .book).filter { $0.severity == .error }
        for issue in issues { add(.init(.bookShape, file: file, path: issue.path, issue.message)) }
        guard issues.isEmpty else { return nil }
        do {
            let book = try BookManifest(json: json)
            if book.bookID != manifest.bookID {
                add(.init(.bookID, file: file, path: "book_id", expected: manifest.bookID, actual: book.bookID, "目録の book_id と違う"))
            }
            return book
        } catch {
            // 形は合っているので、ここに来るのはページの範囲が逆のとき
            add(.init(error.path == "capture" ? .bookShape : .bookChapter, file: file, path: error.path, error.message))
            return nil
        }
    }

    private struct Line {
        var number: Int
        var block: Block
    }

    private mutating func readBlocks(_ data: Data) -> [Line] {
        let file = "blocks.jsonl"
        var out: [Line] = [], number = 0
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: false) {
            number += 1
            guard line.contains(where: { $0 != 0x20 && $0 != 0x09 && $0 != 0x0D }) else { continue }
            let json: JSONValue
            do { json = try JSONValue(parsing: Data(line)) } catch {
                add(.init(.blockJSON, file: file, line: number, "JSON として読めない: \(error)"))
                continue
            }
            do {
                let block = try Block(json: json)
                let hash = Digest.sha256Hex(Data(block.text.utf8))
                if hash != block.sha256 {
                    add(.init(.blockHash, file: file, line: number, path: "sha256", expected: hash, actual: block.sha256, "text のハッシュと違う"))
                }
                out.append(Line(number: number, block: block))
            } catch {
                add(.init(.blockShape, file: file, line: number, path: error.path, error.message))
            }
        }
        if out.isEmpty, counts[.blockJSON] == nil, counts[.blockShape] == nil { add(.init(.blockShape, file: file, "ブロックが 1 つも無い")) }
        return out
    }

    private mutating func checkChapters(_ book: BookManifest, _ manifest: DeliveryManifest) {
        let file = "book.json"
        var ids: Set<String> = []
        var previous: BookManifest.Chapter?
        for chapter in book.chapters {
            let path = "chapters[\(chapter.id)]"
            if !KocrURI.isID(chapter.id) {
                add(.init(.bookChapter, file: file, path: path, actual: chapter.id, "chapter_id は英数字と - _ だけの 64 文字以内にする"))
            }
            if !ids.insert(chapter.id).inserted { add(.init(.bookChapter, file: file, path: path, actual: chapter.id, "同じ chapter_id が 2 つある")) }
            if let previous {
                if previous.index == chapter.index {
                    add(.init(.bookChapter, file: file, path: path + ".index", actual: String(chapter.index), "章 \(previous.id) と index が同じで、順番が決まらない"))
                }
                // 章の境目が 1 ページの中にあることはあるので、同じページで終わって始まるのはよい。
                if chapter.pages.lowerBound < previous.pages.upperBound {
                    add(.init(.bookChapter, .warning, file: file, path: path + ".seq_start", actual: String(chapter.pages.lowerBound), "前の章 \(previous.id)（\(previous.pages.upperBound) まで）と重なる"))
                }
            }
            if !book.capture.contains(chapter.pages.lowerBound) || !book.capture.contains(chapter.pages.upperBound) {
                add(.init(.bookChapter, .warning, file: file, path: path, expected: "\(book.capture)", actual: "\(chapter.pages)", "capture の範囲の外にある"))
            }
            for (name, value) in [("md", chapter.markdown), ("audio", chapter.audio), ("timing", chapter.timing)] {
                if let value, manifest.file(value) == nil {
                    add(.init(.bookFile, file: file, path: "\(path).\(name)", actual: value, "目録に無いファイルを指している"))
                }
            }
            previous = chapter
        }
    }

    private mutating func checkFigures(_ book: BookManifest, _ manifest: DeliveryManifest, _ blocks: [Line]) {
        let file = "book.json"
        let chapters = Set(book.chapters.map(\.id)), keys = Set(blocks.map(\.block.key))
        var ids: Set<String> = []
        for figure in book.figures {
            let path = "figures[\(figure.id)]"
            let page = String(figure.seq)
            let expected = "f" + String(repeating: "0", count: max(0, 4 - page.count)) + page + "-\(figure.order)"
            if figure.id != expected {
                add(.init(.bookFigure, file: file, path: path + ".fig_id", expected: expected, actual: figure.id, "fig_id は f<seq 4 桁>-<ページ内の順番>"))
            }
            if !ids.insert(figure.id).inserted { add(.init(.bookFigure, file: file, path: path, actual: figure.id, "同じ fig_id が 2 つある")) }
            if !chapters.contains(figure.chapterID) {
                add(.init(.bookFigure, file: file, path: path + ".chapter_id", actual: figure.chapterID, "無い章を指している"))
            }
            if manifest.file(figure.file) == nil {
                add(.init(.bookFile, file: file, path: path + ".file", actual: figure.file, "目録に無いファイルを指している"))
            }
            if !keys.contains(figure.anchor) {
                add(.init(.bookFigure, file: file, path: path + ".anchor", actual: figure.anchor.description, "無いブロックを指している"))
            }
        }
    }

    private mutating func checkBlocks(_ lines: [Line], _ book: BookManifest) {
        func problem(_ check: DeliveryProblem.Check, _ line: Line, _ path: String, _ actual: String?, _ message: String, isWarning: Bool = false) -> DeliveryProblem {
            .init(check, isWarning ? .warning : .error, file: "blocks.jsonl", line: line.number, path: path, actual: actual, message)
        }
        let chapters = Dictionary(book.chapters.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), figures = Set(book.figures.map(\.id))
        let continued = Dictionary(lines.map { ($0.block.key, !$0.block.continuation.isEmpty) }, uniquingKeysWith: { a, _ in a })
        var seen: Set<BlockKey> = [], claimed: Set<BlockKey> = []
        var last: BlockKey?
        for line in lines {
            let block = line.block
            if !seen.insert(block.key).inserted { add(problem(.blockKey, line, "seq", "\(block.key)", "同じキー（seq-idx）が 2 つある")) }
            if let last, block.key < last { add(problem(.blockOrder, line, "seq", "\(block.key)", "前の行（\(last)）より前のブロック。本文の順に並べ直して読む", isWarning: true)) }
            last = block.key

            if let id = block.chapterID {
                if let chapter = chapters[id] {
                    if !chapter.pages.contains(block.key.seq) {
                        add(problem(.blockChapter, line, "chapter_id", id, "ページ \(block.key.seq) は、この章の範囲（\(chapter.pages)）の外", isWarning: true))
                    }
                } else {
                    add(problem(.blockChapter, line, "chapter_id", id, "無い章を指している"))
                }
            }
            switch (block.kind, block.figureID) {
            case (.figure, nil): add(problem(.blockFigure, line, "fig_id", nil, "図のブロックには fig_id が要る"))
            case (_, let id?) where !figures.contains(id): add(problem(.blockFigure, line, "fig_id", id, "book.json に無い図を指している"))
            default: break
            }
            for part in block.continuation {
                let reason: String?
                switch continued[part] {
                case nil: reason = "無いブロックを続きにしている"
                case true?: reason = "続きのブロックが、さらに cont を持っている。代表のブロックに全部を並べる"
                case false?: reason = part <= block.key ? "続きは後ろのブロックでなければならない" : claimed.insert(part).inserted ? nil : "2 つのブロックの続きになっている"
                }
                if let reason { add(problem(.blockContinuation, line, "cont", "\(part)", reason)) }
            }
        }
    }

    /// 時刻対応は任意なので、壊れていても本は取り込む（端末内 TTS で作った音声を使う。§8.4）。
    private mutating func checkTimings(_ book: BookManifest, _ blocks: [Line]) {
        let keys = Set(blocks.map(\.block.key))
        for chapter in book.chapters {
            guard let file = chapter.timing else { continue }
            do {
                let timing = try ChapterTiming(json: try JSONValue(parsing: try Data(contentsOf: url(file))))
                if timing.chapterID != chapter.id {
                    add(.init(.timing, .warning, file: file, path: "chapter_id", expected: chapter.id, actual: timing.chapterID, "章が違う"))
                }
                if timing.audio != chapter.audio {
                    add(.init(.timing, .warning, file: file, path: "audio", expected: chapter.audio, actual: timing.audio, "book.json の音声と違う"))
                }
                for (i, segment) in timing.segments.enumerated() where !keys.contains(segment.key) {
                    add(.init(.timing, .warning, file: file, path: "segments[\(i)]", actual: "\(segment.key)", "無いブロックを指している"))
                }
            } catch let error as FieldError {
                add(.init(.timing, .warning, file: file, path: error.path, error.message))
            } catch {
                add(.init(.timing, .warning, file: file, "読めない: \(error)"))
            }
        }
    }
}
