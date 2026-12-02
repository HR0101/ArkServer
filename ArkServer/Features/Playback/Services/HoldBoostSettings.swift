import Foundation

/// スペースキー長押しで速く再生する機能の設定．
///
/// 値は毎回 UserDefaults から読み直す．設定画面（`@AppStorage`）と再生画面が別々に持っても，
/// 設定を変えた直後の長押しから新しい値が効く．保存されている値が範囲外でも，読むときに丸める．
nonisolated struct HoldBoostSettings {
    enum Keys {
        static let isEnabled = "playback.holdBoost.isEnabled"
        static let thresholdMilliseconds = "playback.holdBoost.thresholdMilliseconds"
    }

    static let defaultIsEnabled = true
    static let defaultThresholdMilliseconds = 300
    /// 長押し中の速度．ユーザーが選んでいる速度（1倍，1.5倍など）に関わらず，常にこの速度にする．
    /// 選んでいる速度に掛け合わせるのではなく，この値そのものへ切り替える．
    static let boostRate = 2.0

    /// 選べる閾値（ミリ秒）．短すぎるとタップを長押しと誤判定し，長すぎると反応が鈍く感じる．
    static let thresholdOptions: [Int] = Array(stride(from: 200, through: 800, by: 50))

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var isEnabled: Bool {
        get { defaults.object(forKey: Keys.isEnabled) as? Bool ?? Self.defaultIsEnabled }
        nonmutating set { defaults.set(newValue, forKey: Keys.isEnabled) }
    }

    var thresholdMilliseconds: Int {
        get {
            let stored = defaults.object(forKey: Keys.thresholdMilliseconds) as? Int
            return Self.clampedThreshold(stored ?? Self.defaultThresholdMilliseconds)
        }
        nonmutating set { defaults.set(Self.clampedThreshold(newValue), forKey: Keys.thresholdMilliseconds) }
    }

    var threshold: Duration { .milliseconds(thresholdMilliseconds) }

    /// 範囲内の最も近い選択肢へ吸着させる．
    static func clampedThreshold(_ value: Int) -> Int {
        thresholdOptions.min { abs($0 - value) < abs($1 - value) } ?? defaultThresholdMilliseconds
    }

    /// 「2」「1.5」「2.25」のような倍率の表記．末尾の 0 は落とす．
    static func rateText(_ value: Double) -> String {
        var text = String(format: "%.2f", value)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }
}
