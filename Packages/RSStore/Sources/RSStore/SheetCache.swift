import Foundation
import RSFormat

/// シートごとのローカルキャッシュ `RSCache/<sheet_id>/`（§3.6・§4.15）。いつ消えても作り直せる。
///
/// 中身（PKDrawing・画像）は RSCanvas のもので、ここは置き場所と、壊れていないことだけを受け持つ。
/// 形式の版・ハッシュ・水位のどれかが合わなければ、無いものとして扱う（§4.16「キャッシュが壊れているとき」）。
public struct SheetCache: Sendable {
    public static let format = "rs-cache/1"

    /// `meta.json` の中身。
    public struct Meta: Codable, Equatable, Sendable {
        /// いまのリージョンと版。版は不変なので、書いたストロークのアンカーはこの版に対して付けてよい。
        public var region: String?
        public var edition: String?
        /// 起動用キャッシュだけ: リージョンの中の見えていた場所と倍率
        public var viewport: Viewport?
        /// どこまでの op を反映したものか（セグメント → 行数）
        public var watermark: [String: Int]
        /// ファイルごとのストロークの並び（PKDrawing の中の順番）
        public var strokes: [String: [UUID]]

        public init(
            region: String? = nil, edition: String? = nil, viewport: Viewport? = nil, watermark: [String: Int], strokes: [String: [UUID]] = [:]
        ) {
            self.region = region; self.edition = edition; self.viewport = viewport; self.watermark = watermark; self.strokes = strokes
        }
    }

    public struct Entry: Equatable, Sendable {
        public var meta: Meta
        /// ファイル名 → 中身（`frame.png`、`pen.pkdrawing` など）
        public var files: [String: Data]
        public init(meta: Meta, files: [String: Data]) { self.meta = meta; self.files = files }
    }

    private struct Envelope: Codable {
        var format: String
        var meta: Meta
        var hashes: [String: String]
    }

    public let root: URL

    public func bootstrap() -> Entry? { load("bootstrap") }
    public func saveBootstrap(_ entry: Entry) throws { try save(entry, "bootstrap") }

    public func region(_ rid: String) -> Entry? { (try? Files.check(path: rid)).flatMap { load("regions/" + rid) } }
    public func saveRegion(_ rid: String, _ entry: Entry) throws {
        try Files.check(path: rid)
        try save(entry, "regions/" + rid)
    }

    /// グリフの並びとブロックの枠。版は不変なので水位は要らない。
    public func layout(_ eid: String) -> Data? {
        guard (try? Files.check(path: eid)) != nil else { return nil }
        return try? Data(contentsOf: root.appending(path: "layout/" + eid))
    }
    public func saveLayout(_ eid: String, _ data: Data) throws {
        try Files.check(path: eid)
        try Files.write(data, to: root.appending(path: "layout/" + eid))
    }

    private func load(_ name: String) -> Entry? {
        let directory = root.appending(path: name)
        guard let envelope = Files.decode(Envelope.self, from: directory.appending(path: "meta.json")), envelope.format == Self.format else { return nil }
        var files: [String: Data] = [:]
        for (file, hash) in envelope.hashes {
            guard (try? Files.check(path: file)) != nil, let data = try? Data(contentsOf: directory.appending(path: file)),
                Digest.sha256Hex(data) == hash
            else { return nil }
            files[file] = data
        }
        return Entry(meta: envelope.meta, files: files)
    }

    /// 別のフォルダに書いてから入れ替える。古い画像と新しいインクが混ざることは無い。
    private func save(_ entry: Entry, _ name: String) throws {
        let fm = FileManager.default, directory = root.appending(path: name), parent = directory.deletingLastPathComponent()
        let temporary = parent.appending(path: ".tmp-" + RSID.random(10)), old = parent.appending(path: ".old-" + RSID.random(10))
        defer { Files.remove(temporary); Files.remove(old) }
        for (file, data) in entry.files {
            try Files.check(path: file)
            try Files.write(data, to: temporary.appending(path: file))
        }
        let envelope = Envelope(format: Self.format, meta: entry.meta, hashes: entry.files.mapValues(Digest.sha256Hex))
        try Files.write(Files.encode(envelope), to: temporary.appending(path: "meta.json"))
        if Files.exists(directory) { try fm.moveItem(at: directory, to: old) }
        try fm.moveItem(at: temporary, to: directory)
    }

    // MARK: 状態のチェックポイント

    /// 端末の中だけのチェックポイント。形は Vault の `snapshots/` と同じで、まだ移していない op も含む。
    private struct CheckpointMeta: Codable {
        var format: String
        var sha256: String
        var latest: String?
    }

    func checkpoint() -> (snapshot: Snapshot, latest: HLCTime?)? {
        let directory = root.appending(path: "state")
        guard let meta = Files.decode(CheckpointMeta.self, from: directory.appending(path: "meta.json")), meta.format == Self.format,
            let data = try? Data(contentsOf: directory.appending(path: "checkpoint.json")), Digest.sha256Hex(data) == meta.sha256,
            let snapshot = try? Snapshot(decoding: data)
        else { return nil }
        return (snapshot, meta.latest.flatMap(HLCTime.init))
    }

    func removeCheckpoint() { Files.remove(root.appending(path: "state")) }

    func saveCheckpoint(_ snapshot: Snapshot, latest: HLCTime?) throws {
        let data = try snapshot.encoded(), directory = root.appending(path: "state")
        // 間で落ちればハッシュが合わず、使われないだけで済む。
        try Files.write(data, to: directory.appending(path: "checkpoint.json"))
        let meta = CheckpointMeta(format: Self.format, sha256: Digest.sha256Hex(data), latest: latest?.description)
        try Files.write(Files.encode(meta), to: directory.appending(path: "meta.json"))
    }
}

/// 見えている場所。座標はリージョンのローカル座標（pt）で、画面の左上。
public struct Viewport: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var zoom: Double
    public init(x: Double, y: Double, zoom: Double) { self.x = x; self.y = y; self.zoom = zoom }
}

/// `launch_state.json`。最後に開いていたシート・場所・道具（§3.5「起動」）。
public struct LaunchState: Codable, Equatable, Sendable {
    public var format = "rs-launch/1"
    public var sheetID: UUID
    public var bookID: String
    public var region: String?
    public var viewport: Viewport?
    /// 道具の状態。中身は RSCanvas が決める JSON の文字列
    public var tool: String?
    public init(sheetID: UUID, bookID: String, region: String? = nil, viewport: Viewport? = nil, tool: String? = nil) {
        self.sheetID = sheetID; self.bookID = bookID; self.region = region; self.viewport = viewport; self.tool = tool
    }
}

/// 変化のたびに呼ばれるので、1 秒にまとめて書く。
final class LaunchStateStore: @unchecked Sendable {
    private let url: URL
    private let scheduler: any StoreScheduler
    private let delay: Int64
    private let lock = NSLock()
    private let io = NSLock()
    private var value: LaunchState?
    private var isScheduled = false

    init(url: URL, scheduler: any StoreScheduler, delay: Int64) {
        self.url = url; self.scheduler = scheduler; self.delay = delay
        value = Files.decode(LaunchState.self, from: url).flatMap { $0.format == "rs-launch/1" ? $0 : nil }
    }

    var current: LaunchState? { lock.withLock { value } }

    func update(_ next: LaunchState) {
        let schedule = lock.withLock { () -> Bool in
            guard next != value else { return false }
            value = next
            defer { isScheduled = true }
            return !isScheduled
        }
        if schedule { scheduler.after(delay) { [weak self] in self?.flush() } }
    }

    func flush() {
        io.withLock {
            let next = lock.withLock { () -> LaunchState? in
                defer { isScheduled = false }
                return isScheduled ? value : nil
            }
            guard let next, let data = try? Files.encode(next) else { return }
            try? Files.write(data, to: url)
        }
    }
}
