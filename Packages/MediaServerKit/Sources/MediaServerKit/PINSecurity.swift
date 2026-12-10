import Foundation

/// PIN 認証の総当たり対策に使う純粋関数群．状態（IP 別の失敗回数）は呼び出し側が保持する．
public enum PINSecurity {
  /// タイミング攻撃を避けるため，長さ・内容を定数時間で比較する．
  public static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
    let ab = Array(a.utf8), bb = Array(b.utf8)
    guard ab.count == bb.count else { return false }
    var diff: UInt8 = 0
    for i in 0..<ab.count { diff |= ab[i] ^ bb[i] }
    return diff == 0
  }

  /// 連続失敗 `failCount` 回に対するロックアウト秒数．`maxAttempts` 未満なら nil（ロックしない）．
  /// しきい値到達後は 30s → 60s → 120s … と倍増し，最大 1 時間でキャップする．
  public static func lockoutDelay(failCount: Int, maxAttempts: Int = 5) -> TimeInterval? {
    guard failCount >= maxAttempts else { return nil }
    let over = failCount - maxAttempts
    return min(3600.0, 30.0 * pow(2.0, Double(over)))
  }
}

/// IP ごとの連続失敗回数とロックアウトを保持し、PIN 検証の入口を一本化する。
/// 通常の認証と「削除時のみ PIN」の両方が同じ経路を通ることで、総当たり対策の抜けを防ぐ。
/// サーバーのワーカースレッドから同時に呼ばれるため NSLock で保護する。
/// 多数の IP から失敗が来てもメモリが増え続けないよう、件数の上限と期限切れの掃除を持つ。
public final class PINLockoutTracker: @unchecked Sendable {
    /// IP ごとの記録．`lastFailure` は掃除の判断に使う．
    private struct Entry {
        var count: Int
        var lockedUntil: Date?
        var lastFailure: Date
    }

    private let lock = NSLock()
    private var failures: [String: Entry] = [:]
    private let maxAttempts: Int
    private let maxEntries: Int
    private let entryTTL: TimeInterval
    private let now: () -> Date

    /// - Parameters:
    ///   - maxAttempts: ロックアウトを始める連続失敗回数。
    ///   - maxEntries: 同時に覚えておく IP の最大数。超えると古いものから忘れる。
    ///   - entryTTL: 最後の失敗からこの秒数が経つと記録を忘れる（ロック中のものは解除まで残す）。
    ///   - now: 現在時刻の供給元（テストで差し替える）。
    public init(
        maxAttempts: Int = 5,
        maxEntries: Int = 1_024,
        entryTTL: TimeInterval = 3_600,
        now: @escaping () -> Date = Date.init
    ) {
        self.maxAttempts = maxAttempts
        self.maxEntries = max(1, maxEntries)
        self.entryTTL = entryTTL
        self.now = now
    }

    public func isLockedOut(_ ip: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let until = failures[ip]?.lockedUntil, until > now() { return true }
        return false
    }

    /// 現在覚えている IP の数（テスト・診断用）。
    public var trackedCount: Int {
        lock.lock(); defer { lock.unlock() }
        return failures.count
    }

    /// PIN を実際に提示したリクエストの成否を記録する。成功なら失敗カウンターをリセットする。
    public func record(ip: String, success: Bool) {
        lock.lock(); defer { lock.unlock() }
        if success {
            failures[ip] = nil
            return
        }
        let current = now()
        var entry = failures[ip] ?? Entry(count: 0, lockedUntil: nil, lastFailure: current)
        // 前回の失敗が TTL より古ければ、数え直す。
        if entry.lastFailure.addingTimeInterval(entryTTL) <= current, (entry.lockedUntil ?? .distantPast) <= current {
            entry = Entry(count: 0, lockedUntil: nil, lastFailure: current)
        }
        entry.count += 1
        entry.lastFailure = current
        if let delay = PINSecurity.lockoutDelay(failCount: entry.count, maxAttempts: maxAttempts) {
            entry.lockedUntil = current.addingTimeInterval(delay)
        }
        failures[ip] = entry
        pruneIfNeeded(at: current)
    }

    /// ロック中なら PIN の正否にかかわらず false。それ以外は定数時間で比較し、結果を記録して返す。
    public func verify(pin: String, expected: String, ip: String) -> Bool {
        if isLockedOut(ip) { return false }
        let ok = PINSecurity.constantTimeEquals(pin, expected)
        record(ip: ip, success: ok)
        return ok
    }

    /// 上限を超えたときだけ掃除する（呼び出し側が lock を持っていること）。
    /// まず期限切れを消し、それでも多ければロックされていない古いものから消す。
    private func pruneIfNeeded(at current: Date) {
        guard failures.count > maxEntries else { return }
        failures = failures.filter { _, entry in
            let expiry = max(entry.lockedUntil ?? .distantPast, entry.lastFailure.addingTimeInterval(entryTTL))
            return expiry > current
        }
        guard failures.count > maxEntries else { return }
        let evictionOrder = failures.sorted { lhs, rhs in
            let lhsLocked = (lhs.value.lockedUntil ?? .distantPast) > current
            let rhsLocked = (rhs.value.lockedUntil ?? .distantPast) > current
            if lhsLocked != rhsLocked { return !lhsLocked }
            return lhs.value.lastFailure < rhs.value.lastFailure
        }
        for (ip, _) in evictionOrder.prefix(failures.count - maxEntries) {
            failures[ip] = nil
        }
    }
}
