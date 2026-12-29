import Foundation
import RSFlow
import RSFormat
import RSStore

@testable import RKSheet

// RSFlow の継ぎ目を、RSStore と RKSheet の実物につなぐ見本。どちらのパッケージも互いを import しないので、アプリ（RSApp）に同じものを置く。

/// `FlowSheet`: 運び方の op を本のシートのログに書き、今の状態を条件の変数に渡す。
struct BookFlowSheet: FlowSheet {
    let sheet: BookSheet
    /// RKListen が数える、今の周回で聞き終えた章の数
    let listened: @Sendable () -> Int
    let today: @Sendable () -> String

    var sheetID: String { sheet.sheetID.rsString }
    var bookID: String { sheet.bookID }
    var bookTitle: String { sheet.session.manifest.title }
    var device: String { sheet.session.device }

    func flowOps() async -> [Op] { sheet.session.withState(\.flowOps) }

    /// 1 回の呼び出しを 1 つの自動のグループにし、まとめて 1 度に積む。
    func append(_ drafts: [FlowDraft]) async throws -> [Op] {
        var ops: [Op] = []
        for draft in drafts {
            let group: SheetSession.Grouping = ops.first?.grp.map { .existing($0) } ?? .automatic
            ops += sheet.session.stamp([draft.body], group, lap: draft.lap)
        }
        try sheet.session.append(ops)
        return ops
    }

    func facts() async -> FlowFacts {
        let facts = sheet.facts()
        var out = FlowFacts(today: today())
        out.lap = facts.lap
        out.lapKind = facts.lapKind
        out.chaptersListened = listened()
        out.chaptersTotal = facts.chaptersTotal
        out.regions = facts.regions.mapValues { .init(phase: $0.phase.rawValue, materialSinceEdition: $0.material.total, edition: $0.edition) }
        out.sheetPhase = facts.phase.rawValue
        out.threads = facts.threads.mapValues { .init(turns: $0.turns, targets: $0.targets) }
        return out
    }
}

/// `FlowFiles`: パスは `_system/flows/` からの相対。
struct VaultFlowFiles: FlowFiles {
    let files: SystemFileStore
    private func path(_ path: String) -> String { "flows/" + path }
    func read(_ path: String) throws -> Data? { try files.read(self.path(path)) }
    func write(_ path: String, _ data: Data, expectedHash: String?) throws {
        do {
            try files.write(self.path(path), data, expectedHash: expectedHash)
        } catch StoreError.conflict {
            throw FlowError.conflict(path)
        }
    }
    func append(_ path: String, _ data: Data) throws { try files.append(self.path(path), data) }
    func list(_ path: String) throws -> [String] { try files.list(self.path(path)) }
}

extension FlowEvent {
    init(_ signal: SheetSignal) { self.init(signal.name, signal.args) }
}

/// 事象を見つけて、運び方に渡す（アプリでは `SheetSession.updates` を受けて回す）。
final class SignalPump {
    let sheet: BookSheet, runner: FlowRunner
    private var watcher: SheetWatcher
    init(_ sheet: BookSheet, _ runner: FlowRunner) {
        self.sheet = sheet; self.runner = runner
        let model = sheet.model()
        watcher = SheetWatcher(model, sheet.facts(model))
    }
    @discardableResult
    func pump() async throws -> [String] {
        let model = sheet.model(), signals = watcher.update(model, sheet.facts(model))
        for signal in signals { try await runner.handle(FlowEvent(signal)) }
        await runner.settle()
        return signals.map(\.name)
    }
    func enter(_ rid: String) async throws {
        guard let signal = watcher.viewportEntered(rid, in: sheet.session.state) else { return }
        try await runner.handle(FlowEvent(signal))
        await runner.settle()
    }
}
