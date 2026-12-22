import SwiftUI

/// 通常再生のシークバーの吸着と「前回までのあらすじ」の設定 (#145)．
struct ClimaxRecapSettingsSection: View {
    @AppStorage(ClimaxRecapSettings.Keys.isSnapEnabled)
    private var isSnapEnabled = ClimaxRecapSettings.defaultIsSnapEnabled
    @AppStorage(ClimaxRecapSettings.Keys.isRecapEnabled)
    private var isRecapEnabled = ClimaxRecapSettings.defaultIsRecapEnabled

    var body: some View {
        SettingsSection(
            title: "盛り上がりへの吸着とあらすじ",
            footer: "どちらも，動画の「シーン抽出」で採用した区間と，再生中に「場面を保存」でストックした場面を使います．まだ無い動画では何も起きません．"
        ) {
            SettingsGroup {
                SettingsRow(
                    title: "シークバーを盛り上がりに吸い付かせる",
                    detail: "通常再生のシークバーを動かすと，盛り上がり・シーンの頭・章の近くでその位置に吸い付き，感圧タッチトラックパッドが軽く鳴ります．"
                ) {
                    SettingsSwitch(title: "シークバーを盛り上がりに吸い付かせる", isOn: $isSnapEnabled)
                }
                SettingsRow(
                    title: "続きから観るときに前回までのあらすじを流す",
                    detail: "前回から\(Int(ClimaxRecapSettings.minimumAwaySeconds / 60))分以上空いて続きから観るとき，続きの位置より前の見どころを15〜30秒ほど流してから続きを再生します．Returnキーで飛ばせます．"
                ) {
                    SettingsSwitch(title: "続きから観るときに前回までのあらすじを流す", isOn: $isRecapEnabled)
                }
            }
        }
    }
}
