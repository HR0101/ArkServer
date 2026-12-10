import Foundation

/// リモートアクセス設定（Tailscale MagicDNS / Cloudflare Tunnel 等）で追加許可する
/// `extraAllowedHostNames` の入力正規化・検証を担う純粋ロジック。
nonisolated enum RemoteAccessHostValidator {
  /// `ServerViewModel.extraAllowedHostsDefaultsKey` と同じ UserDefaults キー。
  static let defaultsKey = "extraAllowedHostNames"
  static let guideURL = URL(string: "https://github.com/HR0101/ArkServer/blob/main/docs/remote-access.md")!

  struct ValidationResult: Equatable, Sendable {
    let validHosts: [String]
    let invalidEntries: [String]
  }

  /// URL スキーム・パス・ポート番号・前後空白を取り除き、小文字ホスト名へ正規化する。
  static func normalizeToken(_ token: String) -> String {
    var value = token.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = value.lowercased()
    if lower.hasPrefix("https://") {
      value = String(value.dropFirst("https://".count))
    } else if lower.hasPrefix("http://") {
      value = String(value.dropFirst("http://".count))
    }

    if let cut = value.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
      value = String(value[..<cut])
    }

    value = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

    if !value.hasPrefix("["), let colon = value.lastIndex(of: ":") {
      let portPart = value[value.index(after: colon)...]
      if !portPart.isEmpty, portPart.allSatisfy(\.isNumber) {
        value = String(value[..<colon])
      }
    }

    while value.hasSuffix(".") {
      value.removeLast()
    }
    return value
  }

  static func isValidHostname(_ host: String) -> Bool {
    guard !host.isEmpty, host.count <= 253 else { return false }
    guard !host.contains(".."), !host.hasPrefix("."), !host.hasSuffix(".") else { return false }

    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    guard !labels.isEmpty else { return false }
    for label in labels {
      guard !label.isEmpty, label.count <= 63 else { return false }
      guard let first = label.first, let last = label.last,
            isAlphanumeric(first), isAlphanumeric(last) else {
        return false
      }
      for ch in label {
        guard isAlphanumeric(ch) || ch == "-" else { return false }
      }
    }
    return true
  }

  private static func isAlphanumeric(_ ch: Character) -> Bool {
    ("a"..."z").contains(ch) || ("0"..."9").contains(ch)
  }

  static func validate(_ raw: String) -> ValidationResult {
    let parts = raw
      .components(separatedBy: CharacterSet(charactersIn: ",\n\r"))
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }

    var valid: [String] = []
    var seen = Set<String>()
    var invalid: [String] = []

    for part in parts {
      let normalized = normalizeToken(part)
      if isValidHostname(normalized) {
        if seen.insert(normalized).inserted {
          valid.append(normalized)
        }
      } else {
        invalid.append(part)
      }
    }
    return ValidationResult(validHosts: valid, invalidEntries: invalid)
  }

  static func normalizedStorageString(from raw: String) -> String {
    validate(raw).validHosts.joined(separator: ",")
  }

  static func defaultsCommand(for raw: String) -> String {
    let normalized = normalizedStorageString(from: raw)
    return "defaults write hr.AllServerForMac \(defaultsKey) \"\(normalized)\""
  }
}
