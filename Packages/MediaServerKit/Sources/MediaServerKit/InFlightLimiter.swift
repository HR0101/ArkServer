import Foundation

/// 同時に処理してよいリクエスト数の上限を管理する．
/// HTTP のワーカースレッドをブロックして待つ処理（サムネイル生成など）が，
/// 大量のリクエストでスレッドを使い切らないよう，上限を超えたら待たせずに断るために使う．
public final class InFlightLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var active = 0

    public init(limit: Int) {
        self.limit = max(1, limit)
    }

    /// 枠が空いていれば確保して true．埋まっていれば何もせず false．
    /// true を返したら，処理の終わりに必ず `leave()` を呼ぶこと．
    public func tryEnter() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard active < limit else { return false }
        active += 1
        return true
    }

    public func leave() {
        lock.lock(); defer { lock.unlock() }
        if active > 0 { active -= 1 }
    }

    /// 現在確保されている枠の数（テスト・診断用）．
    public var activeCount: Int {
        lock.lock(); defer { lock.unlock() }
        return active
    }
}
