import Foundation
import Testing
@testable import ArkServer

/// ワンタイム QR ペアリング・端末セッション強制ログアウト・閲覧専用ゲスト PIN 権限検証（#125）。
struct DeviceSessionManagerTests {
  @Test func pairingTokenIsSingleUseHonorsExpiryAndIssuesHashedSession() throws {
    let manager = DeviceSessionManager()
    let now = Date(timeIntervalSince1970: 1_000_000)

    let token = manager.issuePairingToken(role: .guestReadOnly, ttlSeconds: 120, now: now)
    let baseURL = try #require(URL(string: "http://192.168.1.10:8080"))
    let qrURL = try #require(token.pairingURL(baseURL: baseURL))
    #expect(qrURL.absoluteString.contains("pair=\(token.token)"))
    #expect(qrURL.absoluteString.contains("role=guestReadOnly"))

    // 1回目は引き換えに成功する。生トークンはハッシュ化して保管される。
    let issued = try manager.redeemPairingToken(
      token.token,
      deviceName: "iPhone 16",
      clientIP: "192.168.1.42",
      now: now.addingTimeInterval(15)
    )
    #expect(issued.session.role == .guestReadOnly)
    #expect(issued.session.tokenHash != issued.rawToken)
    #expect(manager.validateSession(rawToken: issued.rawToken, now: now.addingTimeInterval(20)) != nil)

    // 同じワンタイムトークンの再利用は拒否される。
    #expect(throws: PairingRedemptionError.alreadyConsumed) {
      _ = try manager.redeemPairingToken(
        token.token,
        deviceName: "Attacker",
        clientIP: "192.168.1.99",
        now: now.addingTimeInterval(25)
      )
    }

    // 有効期限切れのトークンは拒否される。
    let expiredToken = manager.issuePairingToken(role: .owner, ttlSeconds: 30, now: now)
    #expect(throws: PairingRedemptionError.expired) {
      _ = try manager.redeemPairingToken(
        expiredToken.token,
        deviceName: "Late",
        clientIP: "192.168.1.50",
        now: now.addingTimeInterval(31)
      )
    }
  }

  @Test func sessionRevocationAndRoleEnforcementForGuestPIN() throws {
    let manager = DeviceSessionManager()
    let now = Date(timeIntervalSince1970: 2_000_000)

    let t1 = manager.issuePairingToken(role: .owner, now: now)
    let t2 = manager.issuePairingToken(role: .guestReadOnly, now: now)
    let s1 = try manager.redeemPairingToken(t1.token, deviceName: "Mac", clientIP: "127.0.0.1", now: now)
    let s2 = try manager.redeemPairingToken(t2.token, deviceName: "iPad", clientIP: "192.168.1.22", now: now)
    #expect(manager.activeSessions(now: now).count == 2)

    // 個別強制ログアウト
    #expect(manager.revokeSession(id: s2.session.id))
    #expect(manager.validateSession(rawToken: s2.rawToken, now: now) == nil)
    #expect(manager.validateSession(rawToken: s1.rawToken, now: now) != nil)

    // 一括ログアウト
    manager.revokeAllSessions()
    #expect(manager.activeSessions(now: now).isEmpty)
    #expect(manager.validateSession(rawToken: s1.rawToken, now: now) == nil)

    // PIN ロール判定
    #expect(DeviceSessionManager.evaluatePIN("123456", ownerPIN: "123456", guestPIN: "654321") == .authorized(.owner))
    #expect(DeviceSessionManager.evaluatePIN("654321", ownerPIN: "123456", guestPIN: "654321") == .authorized(.guestReadOnly))
    #expect(DeviceSessionManager.evaluatePIN("000000", ownerPIN: "123456", guestPIN: "654321") == .denied)

    // 閲覧専用ゲストは読み取り/再生のみ許可され、更新・削除は拒否される。
    #expect(AccessRole.guestReadOnly.allowsRoute(method: "GET", path: "/albums"))
    #expect(AccessRole.guestReadOnly.allowsRoute(method: "GET", path: "/video/123"))
    #expect(!AccessRole.guestReadOnly.allowsRoute(method: "POST", path: "/deleteVideos"))
    #expect(!AccessRole.guestReadOnly.allowsRoute(method: "PUT", path: "/sync"))
    #expect(!AccessRole.guestReadOnly.allowsRoute(method: "POST", path: "/upload"))
    #expect(!AccessRole.guestReadOnly.allowsRoute(method: "DELETE", path: "/trash"))
  }
}
