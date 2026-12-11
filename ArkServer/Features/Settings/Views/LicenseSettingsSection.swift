import SwiftUI

/// 設定ページの「ライセンス」項目。アプリ本体と組み込み依存ライブラリのライセンス全文を表示する。
struct LicenseSettingsSection: View {
  private let thirdPartyText = AppLicenses.loadThirdPartyLicensesText()

  var body: some View {
    VStack(alignment: .leading, spacing: 28) {
      SettingsSection(title: "ArkServer") {
        SettingsGroup {
          SettingsRow(
            title: "プロジェクトライセンス",
            detail: AppLicenses.projectLicenseSummary
          ) {
            Text("MIT")
              .font(.appCaption.weight(.semibold))
              .foregroundStyle(NeomorphicTheme.muted)
          }
        }
      }

      SettingsSection(
        title: "サードパーティライセンス",
        footer: "配布バンドル内の THIRD_PARTY_LICENSES.txt と同一の内容を表示しています．"
      ) {
        SettingsGroup {
          SettingsRow(
            title: "Hummingbird 2 と SwiftNIO などの Swift Server 系パッケージ",
            detail: "https://github.com/hummingbird-project/hummingbird（v2.29.0）"
          ) {
            Text("Apache-2.0")
              .font(.appCaption.weight(.semibold))
              .foregroundStyle(NeomorphicTheme.muted)
          }

          SettingsRow(
            title: "GRDB.swift",
            detail: "https://github.com/groue/GRDB.swift（v7.12.1）"
          ) {
            Text("MIT")
              .font(.appCaption.weight(.semibold))
              .foregroundStyle(NeomorphicTheme.muted)
          }

          ScrollView {
            Text(thirdPartyText)
              .font(.system(.caption, design: .monospaced))
              .foregroundStyle(NeomorphicTheme.ink)
              .textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(14)
          }
          .frame(maxHeight: 320)
        }
      }
    }
  }
}
