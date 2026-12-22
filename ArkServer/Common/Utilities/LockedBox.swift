import Foundation

nonisolated final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value

    init(_ value: Value) {
        _value = value
    }

    var value: Value {
        get { lock.withLock { _value } }
        set { lock.withLock { _value = newValue } }
    }

    /// ロックしたまま，値をその場で書き換える。
    ///
    /// 辞書や配列の要素を足すときは，`box.value[key] = x` ではなくこちらを使う。`value` 経由だと，
    /// 1 件ごとに中身が丸ごとコピーされ，読み書きの間にほかのスレッドが足した分も失われる。
    /// `body` の中から同じ `LockedBox` に触ってはいけない（ロックが重なって止まる）。
    func withValue<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&_value)
    }
}
