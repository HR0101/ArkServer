import SwiftUI

/// ワンタイム QR ペアリングコード発行・接続中端末セッション管理・閲覧専用ゲスト案内パネル（#125）。
struct DeviceSessionManagementView: View {
  let sessionManager: DeviceSessionManager
  let serverBaseURL: URL?

  @State private var selectedPairingRole: AccessRole = .guestReadOnly
  @State private var issuedPairing: OneTimePairingToken?
  @State private var sessions: [DeviceSession] = []

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack {
        Label("端末ペアリング・セッション管理", systemImage: "qrcode.viewfinder")
          .font(.appTitle)
        Spacer()
        if !sessions.isEmpty {
          Button("全端末をログアウト", role: .destructive) {
            sessionManager.revokeAllSessions()
            refreshSessions()
          }
        }
      }

      HStack(alignment: .top, spacing: 20) {
        VStack(alignment: .leading, spacing: 10) {
          Text("ワンタイム QR ペアリング（120秒有効・1回限り）")
            .font(.appBodyStrong)
          Picker("付与する権限", selection: $selectedPairingRole) {
            ForEach(AccessRole.allCases, id: \.self) { role in
              Text(role.displayName).tag(role)
            }
          }
          .pickerStyle(.segmented)
          .frame(maxWidth: 280)

          Button("ペアリング QR を発行") {
            issuedPairing = sessionManager.issuePairingToken(role: selectedPairingRole)
          }
          .disabled(serverBaseURL == nil)

          if let issuedPairing, let baseURL = serverBaseURL, let qrURL = issuedPairing.pairingURL(baseURL: baseURL) {
            HStack(spacing: 12) {
              QRCodeView(text: qrURL.absoluteString, size: 112)
              VStack(alignment: .leading, spacing: 4) {
                Text("権限: \(issuedPairing.role.displayName)")
                  .font(.appCaptionStrong)
                Text("1度使用されるか 120 秒経過すると無効になります．")
                  .font(.appCaption)
                  .foregroundStyle(.secondary)
              }
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }

      Divider()

      VStack(alignment: .leading, spacing: 8) {
        Text("アクティブな端末セッション（\(sessions.count)台）")
          .font(.appBodyStrong)

        if sessions.isEmpty {
          Text("現在ペアリング済みの端末セッションはありません．")
            .font(.appCaption)
            .foregroundStyle(.secondary)
        } else {
          ForEach(sessions) { session in
            HStack(spacing: 12) {
              VStack(alignment: .leading, spacing: 2) {
                Text("\(session.deviceName)（\(session.role.displayName)）")
                  .font(.appBody)
                Text("\(session.clientIP) · 最終アクセス \(session.lastSeenAt.formatted(date: .omitted, time: .shortened))")
                  .font(.appCaption)
                  .foregroundStyle(.secondary)
              }
              Spacer()
              Button("ログアウト", role: .destructive) {
                sessionManager.revokeSession(id: session.id)
                refreshSessions()
              }
            }
            .padding(.vertical, 4)
          }
        }
      }
    }
    .padding(20)
    .onAppear { refreshSessions() }
  }

  private func refreshSessions() {
    sessions = sessionManager.activeSessions()
  }
}
