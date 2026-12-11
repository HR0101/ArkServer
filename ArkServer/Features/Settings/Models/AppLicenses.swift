import Foundation

/// アプリ本体およびサードパーティ依存ライブラリのライセンス情報。
nonisolated enum AppLicenses {
  static let resourceName = "THIRD_PARTY_LICENSES"
  static let resourceExtension = "txt"
  static let projectLicenseSummary = "MIT License — Copyright (c) 2024-2026 HR0101"

  static func bundledResourceURL(in bundle: Bundle = .main) -> URL? {
    bundle.url(forResource: resourceName, withExtension: resourceExtension)
      ?? bundle.url(forResource: resourceName, withExtension: resourceExtension, subdirectory: "Resources")
  }

  static func loadThirdPartyLicensesText(in bundle: Bundle = .main) -> String {
    if let url = bundledResourceURL(in: bundle),
       let text = try? String(contentsOf: url, encoding: .utf8),
       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return text
    }
    return fallbackNoticeText
  }

  /// 同梱の THIRD_PARTY_LICENSES.txt を読めないときに出す短い案内。全文は同梱の txt とリポジトリにある。
  private static let fallbackNoticeText = """
    ArkServer
    Copyright (c) 2024-2026 HR0101
    Licensed under the MIT License (see LICENSE in repository root).

    ================================================================================
    Third-Party Software Notices and Licenses
    ================================================================================

    ArkServer uses Hummingbird 2, SwiftNIO and other Swift Server packages
    (Apache License 2.0), and GRDB.swift (MIT License).
    The full license texts and notices are in THIRD_PARTY_LICENSES.txt
    and in the repository: https://github.com/HR0101/ArkServer
    """
}
