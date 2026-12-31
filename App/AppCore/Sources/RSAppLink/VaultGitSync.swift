import Foundation
import RSGit
import RSStore

/// 画面H に出す、アプリ内 git の様子。
public struct GitSyncStatus: Equatable, Sendable {
    public var isSyncing = false
    public var lastSuccessAt: Date?
    public var lastError: String?
    public var pendingPush = false
    public var head: String?
    public init() {}
}

/// 書き込みの切れ目に、Vault の見えるフォルダを commit し、設定があれば GitHub へ push する。
/// ネットワークや認証の失敗ではファイルを触らず、次の切れ目・オンライン復帰でやり直す。
public final class VaultGitSync: @unchecked Sendable {
    private let store: Store
    private let remoteURL: @Sendable () -> String
    private let token: @Sendable () -> String?
    /// 状態が変わった。どの列で呼ばれてもよいように、呼び出し側で画面へ回す
    public var notify: @Sendable () -> Void
    private let lock = NSLock()
    private var generation = 0
    private var isRunning = false
    private var isQueued = false
    private var current = GitSyncStatus()

    public init(store: Store, remoteURL: @escaping @Sendable () -> String, token: @escaping @Sendable () -> String?) {
        self.store = store; self.remoteURL = remoteURL; self.token = token; notify = {}
    }

    public var status: GitSyncStatus { lock.withLock { current } }

    /// `Store` の移し替えが終わった。失敗した回は、Vault の内容が境目に揃っていないので送らない。
    public func transferFinished(_ transfer: VaultTransfer.Status) {
        guard transfer.lastError == nil else { return }
        request()
    }

    /// 手動・起動時・オンライン復帰からの依頼。設定が無ければ、ローカルの commit だけは進める。
    public func request() {
        let ticket: Int? = lock.withLock {
            if isRunning {
                isQueued = true
                return nil
            }
            isRunning = true
            generation += 1
            current.isSyncing = true
            return generation
        }
        guard let ticket else { return }
        notify()
        run(ticket)
    }

    private func run(_ ticket: Int) {
        let store = store, remote = remoteURL().trimmingCharacters(in: .whitespacesAndNewlines), auth = token()
        Task.detached(priority: .utility) { [self] in
            let report: GitSyncReport
            do {
                guard let root = store.openedVault?.root else { throw GitError.invalidRepository }
                let git = try GitRepository(root: root)
                if remote.isEmpty {
                    let commit = try git.commitAll()
                    report = GitSyncReport(committed: commit != nil, merged: false, pushed: false, pendingPush: true, head: git.headID, problem: "GitHub リポジトリはまだ設定されていません")
                } else {
                    report = try git.synchronize(remoteURL: remote, token: auth)
                }
            } catch {
                report = GitSyncReport(committed: false, merged: false, pushed: false, pendingPush: true, head: nil, problem: describe(error))
            }
            finish(ticket, report: report)
        }
    }

    private func finish(_ ticket: Int, report: GitSyncReport) {
        let next: Int? = lock.withLock {
            guard generation == ticket else { return nil }
            current.isSyncing = false
            current.pendingPush = report.pendingPush
            current.head = report.head
            current.lastError = report.problem
            if report.pushed { current.lastSuccessAt = Date(); current.lastError = nil }
            if isQueued {
                isQueued = false
                generation += 1
                current.isSyncing = true
                return generation
            }
            isRunning = false
            return nil
        }
        notify()
        if let next { run(next) }
    }

    private func describe(_ error: Error) -> String {
        switch error as? GitError {
        case .libgit2(let operation, let message): return operation + ": " + message
        case .incompatibleVault: return "GitHub リポジトリが、このノートの Vault と違います。ノート専用の空の private リポジトリを選んでください"
        case .invalidRepository: return "保存場所を git のリポジトリとして開けませんでした"
        case nil: return "\(error)"
        }
    }
}
