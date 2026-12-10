import SwiftUI

/// 「設定 ＞ サーバー保護」内に配置する、Tailscale / Cloudflare Tunnel 向けホスト許可補助とガイド導線。
struct RemoteAccessSettingsSection: View {
  @AppStorage(RemoteAccessHostValidator.defaultsKey) private var extraAllowedHostNames = ""

  private var validation: RemoteAccessHostValidator.ValidationResult {
    RemoteAccessHostValidator.validate(extraAllowedHostNames)
  }

  private var canNormalize: Bool {
    let normalized = RemoteAccessHostValidator.normalizedStorageString(from: extraAllowedHostNames)
    return !extraAllowedHostNames.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && validation.invalidEntries.isEmpty
      && normalized != extraAllowedHostNames
  }

  var body: some View {
    SettingsSection(
      title: "リモートアクセス（Tailscale / Cloudflare Tunnel）",
      footer: "ルーターのポート開放は行わず，Tailscale Serve や Cloudflare Tunnel 経由での接続を推奨します．ホスト名の追加・変更後はサーバーを停止して再起動してください．"
    ) {
      SettingsGroup {
        SettingsRow(
          title: "追加で許可するホスト名",
          detail: "MagicDNS（例: mac.tailnet.ts.net）や独自ドメインをカンマ区切りで指定します（ポート番号不要）．"
        ) {
          HStack(spacing: 8) {
            TextField(
              "mac.tailnet.ts.net, ark.example.net",
              text: $extraAllowedHostNames
            )
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(width: 240)

            if canNormalize {
              Button("整形") {
                extraAllowedHostNames = RemoteAccessHostValidator.normalizedStorageString(
                  from: extraAllowedHostNames
                )
              }
              .buttonStyle(.quiet)
              .help("https:// やポート番号・余分な空白を取り除いて保存形式に整えます")
            }
          }
        }

        if !validation.invalidEntries.isEmpty {
          SettingsRow(
            title: "ホスト名の形式を確認してください",
            detail: "無効な入力: \(validation.invalidEntries.joined(separator: ", "))"
          ) {
            Image(systemName: "exclamationmark.triangle.fill")
              .foregroundStyle(NeomorphicTheme.caution)
          }
        } else if !validation.validHosts.isEmpty {
          SettingsRow(
            title: "許可中のリモートホスト",
            detail: validation.validHosts.joined(separator: ", ")
          ) {
            Text("\(validation.validHosts.count)件")
              .font(.appCaption.monospacedDigit())
              .foregroundStyle(NeomorphicTheme.muted)
          }
        }

        SettingsRow(
          title: "リモートアクセスガイド",
          detail: "Tailscale Serve / Cloudflare Tunnel + Cloudflare Access の手順と Host / Origin 設定を確認します．"
        ) {
          Link("ガイドを開く", destination: RemoteAccessHostValidator.guideURL)
        }
      }
    }
  }
}
