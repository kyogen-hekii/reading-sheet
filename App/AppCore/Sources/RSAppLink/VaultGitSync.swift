import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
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

private enum GitHubRemoteError: Error {
    case notPrivate
    case unverified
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
            var committed = false
            var head: String?
            do {
                guard let root = store.openedVault?.root else { throw GitError.invalidRepository }
                let git = try GitRepository(root: root)
                // 公開範囲の確認や通信ができなくても、書き込みの切れ目は先に端末内の履歴へ残す。
                committed = try git.commitAll() != nil
                head = git.headID
                if remote.isEmpty {
                    report = GitSyncReport(committed: committed, merged: false, pushed: false, pendingPush: true, head: head, problem: "GitHub リポジトリはまだ設定されていません")
                } else {
                    try await ensurePrivateGitHub(remote: remote, token: auth)
                    var synchronized = try git.synchronize(remoteURL: remote, token: auth)
                    synchronized.committed = synchronized.committed || committed
                    report = synchronized
                }
            } catch {
                report = GitSyncReport(committed: committed, merged: false, pushed: false, pendingPush: true, head: head, problem: describe(error))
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

    /// `https://github.com/<owner>/<repo>.git` が private であることを、送る前に GitHub API で確かめる。
    /// 確かめられないときは送らない。間違って公開リポジトリを指定したときに、ノートを出さないためである。
    private func ensurePrivateGitHub(remote: String, token: String?) async throws {
        guard let url = URL(string: remote), url.scheme == "https", url.host == "github.com" else { return }
        var path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.hasSuffix(".git") { path.removeLast(4) }
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return }
        guard let token, !token.isEmpty, let api = URL(string: "https://api.github.com/repos/" + parts[0] + "/" + parts[1]) else { throw GitHubRemoteError.unverified }
        var request = URLRequest(url: api)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("ReadingSheet", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request), let http = response as? HTTPURLResponse, http.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let isPrivate = object["private"] as? Bool
        else { throw GitHubRemoteError.unverified }
        guard isPrivate else { throw GitHubRemoteError.notPrivate }
    }

    private func describe(_ error: Error) -> String {
        if let error = error as? GitHubRemoteError {
            switch error {
            case .notPrivate: return "GitHub リポジトリが公開になっています。ノート専用の private リポジトリを選んでください"
            case .unverified: return "GitHub リポジトリが private か確かめられませんでした。URL・トークン・ネットワークを確かめてください"
            }
        }
        switch error as? GitError {
        case .libgit2(let operation, let message): return operation + ": " + message
        case .incompatibleVault: return "GitHub リポジトリが、このノートの Vault と違います。ノート専用の空の private リポジトリを選んでください"
        case .invalidRepository: return "保存場所を git のリポジトリとして開けませんでした"
        case .cloudFileEvicted: return "保存場所に、クラウドへ退避されたファイルがあります。ファイルを端末へ取り寄せてから送り直します"
        case nil: return "\(error)"
        }
    }
}
