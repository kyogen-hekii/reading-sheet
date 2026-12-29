import Foundation

/// いつ移すかの判断（§4.20「移し替えの契機」）。時計を持たない純粋な値。
struct TransferSchedule: Sendable {
    let tuning: StoreTuning
    /// 最後にジャーナルへ書いた時刻
    private(set) var lastChange: Int64?
    /// 移し残しができた時刻
    private(set) var pendingSince: Int64?
    private(set) var lastSuccess: Int64?
    /// すぐ移すよう頼まれている
    private var isRequested = false
    /// 裏に回るところ。間隔もやり直しの待ちも無視する
    private var isUrgent = false
    private var failures = 0
    private var lastAttempt: Int64?

    init(tuning: StoreTuning, lastSuccess: Int64? = nil) { self.tuning = tuning; self.lastSuccess = lastSuccess }

    mutating func changed(at now: Int64) {
        lastChange = now
        pendingSince = pendingSince ?? now
    }

    mutating func request(_ reason: VaultTransfer.Reason) {
        isRequested = true
        if reason == .background { isUrgent = true }
    }

    /// Vault が開いた。前の失敗の待ちは引き継がない。
    mutating func reset() { failures = 0 }

    /// 次に移す時刻。移すものが無ければ nil。
    func due(_ now: Int64) -> Int64? {
        if isUrgent { return now }
        var time: Int64
        if isRequested {
            time = now
        } else if let pendingSince, let lastChange {
            // 書くのをやめて 20 秒たったときか、休まず書き続けて 5 分たったとき。
            // 5 分は、移し残しができてから数える（しばらく書かなかった後の最初の 1 画で、すぐ動かないように）。
            time = min(lastChange + tuning.idleDelay, max(pendingSince, lastSuccess ?? pendingSince) + tuning.continuousLimit)
        } else {
            return nil
        }
        if let lastSuccess { time = max(time, lastSuccess + tuning.minimumInterval) }
        if failures > 0, let lastAttempt, !tuning.retryDelays.isEmpty {
            time = max(time, lastAttempt + tuning.retryDelays[min(failures, tuning.retryDelays.count) - 1])
        }
        return time
    }

    /// 始める。この後に来た変更と依頼は、次の回に回る。
    mutating func began(at now: Int64) {
        isRequested = false
        isUrgent = false
        lastAttempt = now
        lastChange = nil
        pendingSince = nil
    }

    /// - Parameter oldest: 残っている分があれば、いちばん古いものの時刻
    mutating func finished(at now: Int64, succeeded: Bool, oldest: Int64?) {
        if succeeded {
            failures = 0
            lastSuccess = now
        } else {
            failures += 1
        }
        if let oldest {
            pendingSince = min(oldest, pendingSince ?? oldest)
            lastChange = lastChange ?? now
            if !succeeded { isRequested = true }
        }
    }
}

/// ジャーナルから Vault への移し替え（§3.4・§4.20）。裏の専用の列で 1 つずつ走る。
public final class VaultTransfer: @unchecked Sendable {
    public enum Reason: String, Sendable { case idle, chapter, close, background, foreground, interval }

    /// 画面H とバナーに使う。
    public struct Status: Equatable, Sendable {
        /// まだ Vault に無い量（バイト）
        public var pendingBytes = 0
        /// 最後に移し終えた時刻（UNIX ミリ秒）
        public var lastSuccessAt: Int64?
        public var lastError: String?
        /// いちばん古い移し残しの時刻
        public var pendingSince: Int64?
        /// 前に移したのに見つからないシート。戻すかどうかを、バナーで尋ねる（`Store.restorePackage`）。
        public var missingPackages: [UUID] = []
        /// 書けずに待っている間に、ほかの書き手が変えていた `_system/` のファイル
        public var systemConflicts: [String] = []
        public init() {}

        /// 移せないまま時間がたった（24 時間）。バナーで知らせる。
        public func isStale(at now: Int64, tuning: StoreTuning = .proposed) -> Bool {
            pendingSince.map { now - $0 > tuning.staleWarning } ?? false
        }
    }

    /// 1 回の移し替えの結果。
    struct Report: Sendable {
        var remainingBytes = 0
        var oldestPending: Int64?
        var missingPackages: [UUID] = []
        var systemConflicts: [String] = []
        var error: String?
    }

    private let scheduler: any StoreScheduler
    private let work: @Sendable (_ shouldStop: @Sendable () -> Bool) -> Report
    private let finished: @Sendable (Status) -> Void
    private let lock = NSLock()
    private var schedule: TransferSchedule
    private var current = Status()
    private var isStopping = false
    /// 予約の番号。新しい予約を入れたら、古い予約は動かない。
    private var ticket = 0
    private let changes = Broadcaster<Status>()

    /// - Parameters:
    ///   - work: 実際に移す。裏の列で呼ぶ
    ///   - finished: 移し終えた後の仕事（チェックポイントと片付け）。同じ列で呼ぶ
    init(
        scheduler: any StoreScheduler, tuning: StoreTuning, lastSuccess: Int64?,
        work: @escaping @Sendable (_ shouldStop: @Sendable () -> Bool) -> Report, finished: @escaping @Sendable (Status) -> Void
    ) {
        self.scheduler = scheduler; self.work = work; self.finished = finished
        schedule = TransferSchedule(tuning: tuning, lastSuccess: lastSuccess)
        current.lastSuccessAt = lastSuccess
    }

    public var status: Status { lock.withLock { current } }
    public var statusUpdates: AsyncStream<Status> { changes.stream() }

    /// まだ移していない分を移すよう頼む。待たずに返り、重なった依頼は 1 回にまとまる。
    public func request(_ reason: Reason) {
        lock.withLock {
            schedule.request(reason)
            if reason != .background { isStopping = false }
        }
        plan()
    }

    /// 裏に回って時間が足りなくなった（`beginBackgroundTask` の期限）。いまのファイルで切り上げる。残りは次に前面に来たとき。
    public func expire() { lock.withLock { isStopping = true } }

    /// ジャーナルに足した。
    func journalChanged(_ bytes: Int) {
        let now = scheduler.nowMS
        lock.withLock {
            schedule.changed(at: now)
            current.pendingBytes += bytes
            current.pendingSince = current.pendingSince ?? now
        }
        plan()
    }

    /// Vault が開いた。移し残しがあればすぐ移す。
    func vaultOpened() {
        lock.withLock { schedule.reset() }
        request(.foreground)
    }

    /// 起動したときに残っていた分。
    func restore(pendingBytes: Int, since: Int64?) {
        guard pendingBytes > 0 else { return }
        lock.withLock {
            current.pendingBytes += pendingBytes
            current.pendingSince = [current.pendingSince, since].compactMap { $0 }.min()
        }
    }

    private func plan() {
        let now = scheduler.nowMS
        let next = lock.withLock { () -> (delay: Int64, ticket: Int)? in
            guard let due = schedule.due(now) else { return nil }
            ticket += 1
            return (due - now, ticket)
        }
        guard let next else { return }
        if next.delay <= 0 {
            scheduler.background { [weak self] in self?.run() }
        } else {
            scheduler.after(next.delay) { [weak self] in
                guard let self, self.lock.withLock({ self.ticket == next.ticket }) else { return }
                self.plan()
            }
        }
    }

    private func run() {
        let now = scheduler.nowMS
        // 列で待っている間に、前の回がまとめて済ませていることがある。
        let isDue = lock.withLock { () -> Bool in
            guard let due = schedule.due(now), due <= now else { return false }
            schedule.began(at: now)
            return true
        }
        guard isDue else { return plan() }
        let report = work { [weak self] in self?.lock.withLock { self?.isStopping ?? true } ?? true }
        let end = scheduler.nowMS
        let status = lock.withLock { () -> Status in
            schedule.finished(at: end, succeeded: report.error == nil, oldest: report.oldestPending)
            isStopping = false
            current.pendingBytes = report.remainingBytes
            current.pendingSince = report.oldestPending
            current.missingPackages = report.missingPackages
            current.systemConflicts = report.systemConflicts
            current.lastError = report.error
            if report.error == nil { current.lastSuccessAt = end }
            return current
        }
        changes.send(status)
        finished(status)
        plan()
    }
}
