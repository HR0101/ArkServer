import CryptoKit
import Foundation
import Security

/// アクセス権限ロール。オーナーは全操作、ゲストは閲覧・再生のみ許可（#125）。
nonisolated enum AccessRole: String, Codable, Equatable, CaseIterable, Sendable {
  case owner
  case guestReadOnly

  var displayName: String {
    switch self {
    case .owner: return "オーナー"
    case .guestReadOnly: return "閲覧専用ゲスト"
    }
  }

  var canMutate: Bool { self == .owner }

  /// HTTP メソッドとパスに対し、このロールが実行を許可されるかを判定する。
  func allowsRoute(method: String, path: String) -> Bool {
    guard self == .guestReadOnly else { return true }
    let upperMethod = method.uppercased()
    guard upperMethod == "GET" || upperMethod == "HEAD" else { return false }

    if path == "/" || path == "/manifest.json" || path == "/icon.png"
      || path == "/albums" || path == "/healthz" || path == "/server/status"
      || path == "/remote/playback" {
      return true
    }
    if path.hasPrefix("/albums/") && (path.hasSuffix("/videos") || path.hasSuffix("/variants")) {
      return true
    }
    if path.hasPrefix("/video/") || path.hasPrefix("/thumbnail/") {
      return true
    }
    return false
  }
}

/// PIN 照合の結果（オーナー / 閲覧専用ゲスト / 拒否）。
nonisolated enum PINAuthorizationOutcome: Equatable, Sendable {
  case authorized(AccessRole)
  case denied
}

/// 1回限りの QR コードペアリングトークン（短命）。
nonisolated struct OneTimePairingToken: Codable, Equatable, Identifiable, Sendable {
  var id: String { token }
  let token: String
  let role: AccessRole
  let createdAt: Date
  let expiresAt: Date
  var isConsumed: Bool

  func pairingURL(baseURL: URL) -> URL? {
    var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
    components?.queryItems = [
      URLQueryItem(name: "pair", value: token),
      URLQueryItem(name: "role", value: role.rawValue)
    ]
    return components?.url
  }
}

/// 認証済み端末のアクティブセッション。生のトークンは保持せず SHA-256 ハッシュのみ保持する。
nonisolated struct DeviceSession: Codable, Equatable, Identifiable, Sendable {
  let id: UUID
  let tokenHash: String
  let deviceName: String
  let clientIP: String
  let role: AccessRole
  let createdAt: Date
  var lastSeenAt: Date
  let expiresAt: Date
}

/// ペアリング成功時に呼び出し元へ1度だけ返す生トークン付きセッション。
nonisolated struct IssuedDeviceSession: Equatable, Sendable {
  let session: DeviceSession
  let rawToken: String
}

nonisolated enum PairingRedemptionError: Error, Equatable, Sendable {
  case unknownToken
  case alreadyConsumed
  case expired
}

/// ワンタイム QR ペアリング・接続中端末セッション管理・閲覧専用ゲスト PIN 照合（#125）。
nonisolated final class DeviceSessionManager: @unchecked Sendable {
  private let lock = NSLock()
  private var pairingTokens: [String: OneTimePairingToken] = [:]
  private var sessionsByHash: [String: DeviceSession] = [:]

  init() {}

  /// 短命・1回限りのペアリングトークンを発行する。
  func issuePairingToken(
    role: AccessRole = .owner,
    ttlSeconds: TimeInterval = 120,
    now: Date = Date()
  ) -> OneTimePairingToken {
    let token = Self.generateSecureToken(byteCount: 24)
    let entry = OneTimePairingToken(
      token: token,
      role: role,
      createdAt: now,
      expiresAt: now.addingTimeInterval(max(10, ttlSeconds)),
      isConsumed: false
    )
    lock.withLock {
      purgeExpiredLocked(now: now)
      pairingTokens[token] = entry
    }
    return entry
  }

  /// ワンタイムトークンを引き換え、端末セッションを発行する。2回目以降または期限切れはエラーを返す。
  func redeemPairingToken(
    _ rawPairingToken: String,
    deviceName: String,
    clientIP: String,
    sessionTTLSeconds: TimeInterval = 7 * 86_400,
    now: Date = Date()
  ) throws -> IssuedDeviceSession {
    try lock.withLock {
      guard var entry = pairingTokens[rawPairingToken] else {
        throw PairingRedemptionError.unknownToken
      }
      if entry.isConsumed {
        throw PairingRedemptionError.alreadyConsumed
      }
      if now >= entry.expiresAt {
        pairingTokens.removeValue(forKey: rawPairingToken)
        throw PairingRedemptionError.expired
      }
      entry.isConsumed = true
      pairingTokens[rawPairingToken] = entry

      let sessionToken = Self.generateSecureToken(byteCount: 32)
      let tokenHash = Self.sha256Hex(sessionToken)
      let trimmedName = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
      let session = DeviceSession(
        id: UUID(),
        tokenHash: tokenHash,
        deviceName: trimmedName.isEmpty ? "Unknown Device" : trimmedName,
        clientIP: clientIP,
        role: entry.role,
        createdAt: now,
        lastSeenAt: now,
        expiresAt: now.addingTimeInterval(max(60, sessionTTLSeconds))
      )
      sessionsByHash[tokenHash] = session
      return IssuedDeviceSession(session: session, rawToken: sessionToken)
    }
  }

  /// クライアントの Bearer / Cookie トークンを検証し、有効なら最終アクセス時刻を更新してセッションを返す。
  func validateSession(rawToken: String, now: Date = Date()) -> DeviceSession? {
    let hash = Self.sha256Hex(rawToken)
    return lock.withLock {
      guard var session = sessionsByHash[hash] else { return nil }
      if now >= session.expiresAt {
        sessionsByHash.removeValue(forKey: hash)
        return nil
      }
      session.lastSeenAt = now
      sessionsByHash[hash] = session
      return session
    }
  }

  @discardableResult
  func revokeSession(id: UUID) -> Bool {
    lock.withLock {
      guard let matchKey = sessionsByHash.first(where: { $0.value.id == id })?.key else {
        return false
      }
      sessionsByHash.removeValue(forKey: matchKey)
      return true
    }
  }

  func revokeAllSessions() {
    lock.withLock {
      sessionsByHash.removeAll()
    }
  }

  func activeSessions(now: Date = Date()) -> [DeviceSession] {
    lock.withLock {
      purgeExpiredLocked(now: now)
      return sessionsByHash.values.sorted { $0.lastSeenAt > $1.lastSeenAt }
    }
  }

  /// オーナー PIN と閲覧専用ゲスト PIN を定数時間比較で照合し、付与するロールを返す。
  static func evaluatePIN(
    _ candidate: String,
    ownerPIN: String,
    guestPIN: String?
  ) -> PINAuthorizationOutcome {
    if !ownerPIN.isEmpty, constantTimeEquals(candidate, ownerPIN) {
      return .authorized(.owner)
    }
    if let guestPIN, !guestPIN.isEmpty, guestPIN != ownerPIN,
       constantTimeEquals(candidate, guestPIN) {
      return .authorized(.guestReadOnly)
    }
    return .denied
  }

  // MARK: - Crypto Helpers

  private func purgeExpiredLocked(now: Date) {
    pairingTokens = pairingTokens.filter { !$0.value.isConsumed && now < $0.value.expiresAt }
    sessionsByHash = sessionsByHash.filter { now < $0.value.expiresAt }
  }

  static func sha256Hex(_ text: String) -> String {
    let digest = SHA256.hash(data: Data(text.utf8))
    return digest.map { String(format: "%02x", $0) }.joined()
  }

  private static func generateSecureToken(byteCount: Int) -> String {
    var bytes = [UInt8](repeating: 0, count: byteCount)
    _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
    return Data(bytes)
      .base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
    let lhs = Array(a.utf8)
    let rhs = Array(b.utf8)
    guard lhs.count == rhs.count else { return false }
    var diff: UInt8 = 0
    for i in lhs.indices {
      diff |= lhs[i] ^ rhs[i]
    }
    return diff == 0
  }
}
