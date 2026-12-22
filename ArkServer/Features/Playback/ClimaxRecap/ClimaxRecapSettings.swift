import Foundation

/// 通常再生のシークバーの吸着と「前回までのあらすじ」の設定 (#145)。
///
/// `HoldBoostSettings` と同じく値は毎回 UserDefaults から読み直す。
/// 設定画面（`@AppStorage`）で変えた直後の操作から効く。
nonisolated struct ClimaxRecapSettings {
    nonisolated enum Keys {
        static let isSnapEnabled = "playback.climaxSnap.isEnabled"
        static let isRecapEnabled = "playback.autoRecap.isEnabled"
    }

    static let defaultIsSnapEnabled = true
    static let defaultIsRecapEnabled = true
    /// 前回観てからこれだけ空いたときだけ，あらすじを流す。続けて観ているときに毎回流れると邪魔になる。
    static let minimumAwaySeconds: TimeInterval = 30 * 60

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isSnapEnabled: Bool {
        defaults.object(forKey: Keys.isSnapEnabled) as? Bool ?? Self.defaultIsSnapEnabled
    }

    var isRecapEnabled: Bool {
        defaults.object(forKey: Keys.isRecapEnabled) as? Bool ?? Self.defaultIsRecapEnabled
    }

    /// あらすじを流してよいか。最後に観た時刻が分からない（初めて）なら流さない。
    static func shouldOfferRecap(lastWatchedAt: Date?, now: Date = Date()) -> Bool {
        guard let lastWatchedAt else { return false }
        return now.timeIntervalSince(lastWatchedAt) >= minimumAwaySeconds
    }
}
