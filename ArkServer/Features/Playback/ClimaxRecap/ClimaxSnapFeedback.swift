import AppKit

/// シークバーが盛り上がり・章に吸い付いた瞬間に，トラックパッドを軽く鳴らす (#145)。
/// 感圧タッチトラックパッドでドラッグしているときだけ感じられる（マウスでは何も起きない）。
@MainActor
enum ClimaxSnapFeedback {
    static func perform() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}
