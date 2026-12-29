import Foundation
import RSFormat

/// ログのどこまでを、どう反映したか。状態と水位を必ず組で持ち歩く。
struct LogView: Sendable {
    typealias Positions = [String: Snapshot.Position]

    private(set) var state: SheetState
    private(set) var undo: UndoStack
    /// セグメント（`<device>/<session>`）ごとの反映した位置。チェックポイントの `upto` になる。
    private(set) var positions: Positions = [:]
    /// チェックポイントから始めたときの、その `upto`。nil なら履歴をすべて持っていて、どこまでも undo できる。
    private(set) var base: Snapshot?
    /// 知っている中でいちばん新しい時刻。畳んだ状態には残らない値もあるので、別に持つ。
    private(set) var latestHLC: HLCTime?

    init(device: String) {
        state = SheetState()
        undo = UndoStack(device: device)
    }

    init(device: String, checkpoint: Snapshot, latestHLC: HLCTime?) {
        state = checkpoint.restore()
        undo = UndoStack(device: device)
        positions = checkpoint.upto
        // 中身の op はもう使わない。使えるかの判定に要る `upto` だけを残す。
        base = Snapshot(state: SheetState(), upto: checkpoint.upto)
        self.latestHLC = [latestHLC, state.latestHLC].compactMap { $0 }.max()
    }

    /// ファイルから読んだ op を足す。undo のスタックは `rebuildUndo` でまとめて作る。
    mutating func merge(_ ops: [Op], segment: String, lines: Int) {
        state.merge(ops)
        for op in ops { note(op) }
        positions[segment, default: .init(lines: 0, groupMax: 0)].lines = max(positions[segment]?.lines ?? 0, lines)
    }

    /// 自分がいま書いた op を足す（時刻順）。
    mutating func append(_ op: Op) {
        state.merge(op)
        note(op)
        undo.record(op)
        if let segment = ScopedID(op.id)?.segment { positions[segment, default: .init(lines: 0, groupMax: 0)].lines += 1 }
    }

    mutating func rebuildUndo(_ ownOps: [Op]) { undo = UndoStack(device: undo.device, ops: ownOps) }

    private mutating func note(_ op: Op) {
        if latestHLC.map({ $0 < op.hlc }) ?? true { latestHLC = op.hlc }
        // `grp_max` は、グループの番号を振ったセグメントの方に付ける。セグメントを区切った後も続く行為（問いの答えなど）は、
        // 番号を振ったのとは別のファイルに op があるので、ファイルごとに数えると見落とす。
        if let id = op.grp.flatMap(ScopedID.init), id.kind == .userGroup {
            var position = positions[id.segment] ?? .init(lines: 0, groupMax: 0)
            position.groupMax = max(position.groupMax, id.number)
            positions[id.segment] = position
        }
    }

    /// そのグループの undo・redo を、いまの状態だけで正しく反映できるか（§4.16「使えなくなる条件」）。
    func canToggle(_ op: Op) -> Bool { base?.isUsable(with: [op]) ?? true }
}

/// シートのログの読み手。自分のデバイスの分はジャーナルから、ほかは Vault から読む（§4.20「読むとき」）。
struct LogLoader: Sendable {
    struct File: Equatable, Sendable {
        var segment: String
        var url: URL
        var inVault: Bool
    }
    struct Loaded: Sendable {
        var view: LogView
        /// 読んだファイルと、読む前の大きさ・日時。次からは、変わったものだけを読む。
        var seen: [String: FileStamp] = [:]
        /// 読めなかった行（ファイルと理由）。
        var issues: [LogIssue] = []
        /// いま読めないファイル（取り寄せ中など）。次の走査で読み直す。
        var unreadable: [String] = []
        var ownOps: [Op] = []
    }

    let device: String
    /// ジャーナルの中のパッケージ
    let journal: URL
    /// Vault の中のパッケージ。開いていないか、まだ無ければ nil
    let vault: URL?
    let coordinator: any VaultCoordinator
    let timeout: Int64
    /// いま書いているセグメント。中身はメモリにあるので読まない。
    var excluding: Set<String> = []

    func files() -> [File] {
        var out: [File] = []
        let ours = list(journal)
        var sizes: [String: Int] = [:]
        for file in ours where !excluding.contains(file.segment) {
            sizes[file.segment] = Files.size(file.url) ?? 0
            out.append(file)
        }
        guard let vault else { return out }
        for var file in list(vault) where !excluding.contains(file.segment) {
            file.inVault = true
            // Vault にある自分のセグメントは、ジャーナルの先頭部分。端末をバックアップから戻した後などで
            // Vault の方が長いときだけ、両方を読む（op は `id` で重ならない）。
            if let size = sizes[file.segment], let theirs = Files.size(file.url), theirs <= size { continue }
            out.append(file)
        }
        return out
    }

    private func list(_ package: URL) -> [File] {
        let root = package.appending(path: "ops")
        return Files.names(in: root).flatMap { device in
            Files.names(in: root.appending(path: device)).filter { $0.hasSuffix(".jsonl") }.map {
                File(segment: device + "/" + $0.dropLast(6), url: root.appending(path: device).appending(path: $0), inVault: false)
            }
        }
    }

    func data(_ file: File) throws -> Data {
        guard file.inVault else { return try Data(contentsOf: file.url) }
        var out = Data()
        try coordinator.read(at: file.url, timeout: timeout) { out = try Data(contentsOf: $0) }
        return out
    }

    /// 履歴をすべて読む。
    /// - Parameter required: ここまでは反映済みだった、という位置。いま届かないものがあれば、履歴は欠けている。
    func full(required: LogView.Positions = [:], progress: ((LoadProgress) -> Void)? = nil) throws -> Loaded {
        var out = Loaded(view: LogView(device: device))
        let files = files()
        for (n, file) in files.enumerated() {
            read(file, into: &out)
            progress?(LoadProgress(done: n + 1, total: files.count))
        }
        for (segment, position) in required where position.lines > 0 && !excluding.contains(segment) {
            guard (out.view.positions[segment]?.lines ?? 0) >= position.lines else { throw StoreError.historyUnavailable }
        }
        out.view.rebuildUndo(out.ownOps)
        return out
    }

    /// ファイル 1 つを読んで足す。チェックポイントから始めた状態には、そこに入っていない op だけを足す。
    ///
    /// 足す op がチェックポイントより前の行為の undo・redo なら、いまは反映できないので `unreadable` に入れる。
    /// 履歴をすべて読めたときに反映される。
    func read(_ file: File, into out: inout Loaded) {
        let stamp = Files.stamp(file.url)
        guard let data = try? data(file) else { return out.unreadable.append(file.url.path) }
        let skipped = out.view.base?.upto[file.segment]?.lines ?? 0
        // 水位より短いのは、まだ届いていないだけ。
        let offset = Files.offset(afterLines: skipped, in: data) ?? data.count
        let segment = Ops.read(data.subdata(in: (data.startIndex + offset)..<data.endIndex))
        if let base = out.view.base, !base.isUsable(with: segment.ops) { return out.unreadable.append(file.url.path) }
        out.view.merge(segment.ops, segment: file.segment, lines: skipped + segment.lines)
        // 増えたファイルは頭から読み直すので、前に見つけた分は入れ替える。
        out.issues.removeAll { $0.segment == file.segment && $0.line > skipped }
        out.issues += segment.issues.map { LogIssue(segment: file.segment, line: $0.line + skipped, reason: $0.reason) }
        out.ownOps += segment.ops.filter { $0.hlc.device == device }
        out.seen[file.url.path] = stamp
    }

    /// 自分のジャーナルのうち、水位より後の op（時刻順）。キャッシュの絵に重ねる分（§3.6 の段階 2）。Vault には触らない。
    func own(after watermark: [String: Int]) -> [Op] {
        list(journal).filter { $0.segment.hasPrefix(device + "/") }.flatMap { file -> [Op] in
            guard let data = try? Data(contentsOf: file.url),
                let offset = Files.offset(afterLines: watermark[file.segment] ?? 0, in: data)
            else { return [] }
            return Ops.read(data.subdata(in: offset..<data.count)).ops
        }.sorted { $0.hlc < $1.hlc }
    }

    /// チェックポイントと、その後の op から状態を作る（F-23 の確定どおり）。使えなければ nil。
    ///
    /// 後の op に、チェックポイントまでに始まったグループの undo・redo があれば使えない。戻す先の古い値がログにしか無いため。
    func resume(from checkpoint: Snapshot, latestHLC: HLCTime?) -> Loaded? {
        var later: [(file: File, ops: [Op], lines: Int, issues: [LogIssue])] = []
        var unreadable: [String] = []
        for file in files() {
            let skipped = checkpoint.upto[file.segment]?.lines ?? 0
            guard let data = try? data(file) else { unreadable.append(file.url.path); continue }
            guard let offset = Files.offset(afterLines: skipped, in: data) else {
                // 自分のジャーナルが水位より短いのは、キャッシュの方が合っていない。ほかの端末の分は、まだ届いていないだけ。
                if !file.inVault { return nil }
                continue
            }
            guard offset < data.count else { continue }
            let segment = Ops.read(data.subdata(in: (data.startIndex + offset)..<data.endIndex))
            let issues = segment.issues.map { LogIssue(segment: file.segment, line: $0.line + skipped, reason: $0.reason) }
            later.append((file, segment.ops, skipped + segment.lines, issues))
        }
        guard checkpoint.isUsable(with: later.flatMap(\.ops)) else { return nil }
        var out = Loaded(view: LogView(device: device, checkpoint: checkpoint, latestHLC: latestHLC))
        for item in later {
            out.view.merge(item.ops, segment: item.file.segment, lines: item.lines)
            out.issues += item.issues
            out.ownOps += item.ops.filter { $0.hlc.device == device }
        }
        // 途中からなので、残りの履歴を裏で読むまで `seen` は空のままにする。
        out.view.rebuildUndo(out.ownOps)
        out.unreadable = unreadable
        return out
    }

    /// Vault のチェックポイントを新しい順に試す。どれも使えなければ nil。
    func resumeFromVault() -> Loaded? {
        guard let vault else { return nil }
        let root = vault.appending(path: "snapshots")
        let candidates = Files.names(in: root).flatMap { device in
            Files.names(in: root.appending(path: device)).filter { $0.hasSuffix(".json") }.map { (name: $0, url: root.appending(path: device).appending(path: $0)) }
        }.sorted { $1.name.utf8.lexicographicallyPrecedes($0.name.utf8) }
        for candidate in candidates {
            guard let data = try? data(File(segment: "", url: candidate.url, inVault: true)), let snapshot = try? Snapshot(decoding: data) else { continue }
            if let loaded = resume(from: snapshot, latestHLC: Checkpoint.time(fileName: candidate.name)) { return loaded }
        }
        return nil
    }
}

public struct LogIssue: Equatable, Sendable {
    public var segment: String
    public var line: Int
    public var reason: FieldError
}

/// 「履歴から復元中」の進み具合。
public struct LoadProgress: Equatable, Sendable {
    public var done: Int
    public var total: Int
}

/// 再生のチェックポイントの作り方（§4.16）。ログを畳んだり消したりはしない。
public enum Checkpoint {
    /// ログの量。
    public struct Volume: Equatable, Sendable {
        public var segments: Int
        public var ops: Int
        public init(segments: Int, ops: Int) { self.segments = segments; self.ops = ops }
        init(_ positions: LogView.Positions) {
            let real = positions.values.filter { $0.lines > 0 }
            self.init(segments: real.count, ops: real.reduce(0) { $0 + $1.lines })
        }
    }

    /// 作る時期か。初めては、セグメントか op が決めた量を超えたとき。その後は、同じ量が増えるごと。
    public static func isDue(_ now: Volume, last: Volume?, tuning: StoreTuning = .proposed) -> Bool {
        let from = last ?? Volume(segments: 0, ops: 0)
        return now.segments - from.segments > tuning.checkpointSegments || now.ops - from.ops > tuning.checkpointOps
    }

    /// `<hlc>.json`。HLC の `:` は Windows のファイル名に使えないので抜く。桁がそろっているので、名前の順は時刻の順のまま。
    static func fileName(_ time: HLCTime) -> String { time.description.filter { $0 != ":" } + ".json" }

    static func time(fileName: String) -> HLCTime? {
        // 2026-12-30T001541.212Z~0003~ipad-… → 2026-12-30T00:15:41.212Z~0003~ipad-…
        var text = Array(fileName.dropLast(5))
        guard fileName.hasSuffix(".json"), text.count > 28 else { return nil }
        text.insert(":", at: 13)
        text.insert(":", at: 16)
        return HLCTime(String(text))
    }
}
