import Foundation
import Testing
@testable import ArkServer

@Suite(.serialized)
struct LicenseAttributionTests {
  @Test
  func bundledThirdPartyLicensesFileIncludesTheFullTextsOfTheLicensesInUse() throws {
    let url = try #require(AppLicenses.bundledResourceURL(in: .main))
    let content = try String(contentsOf: url, encoding: .utf8)

    // HTTP サーバー(Hummingbird 2 と SwiftNIO など)は Apache License 2.0。全文と，実行時ライブラリ例外つきの版を含む
    #expect(content.contains("Apache License"))
    #expect(content.contains("Version 2.0, January 2004"))
    #expect(content.contains("Runtime Library Exception"))
    #expect(content.contains("The Hummingbird Project"))
    // ライブラリの保存(GRDB.swift)は MIT License。全文を含む
    #expect(content.contains("Gwendal Roué"))
    #expect(content.contains("Permission is hereby granted, free of charge"))
    // 削除した依存(Swifter)の表記は残さない
    #expect(!content.contains("Swifter"))
  }

  /// 依存を足したのに，ライセンス表記を足し忘れることを防ぐ。
  /// Package.resolved にあるパッケージは，すべて THIRD_PARTY_LICENSES.txt に名前が載っていること。
  @Test
  func everyResolvedPackageIsListedInTheThirdPartyLicenses() throws {
    let url = try #require(AppLicenses.bundledResourceURL(in: .main))
    let content = try String(contentsOf: url, encoding: .utf8).lowercased()

    let repositoryRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    let resolved = repositoryRoot
      .appendingPathComponent("ArkServer.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
    let data = try Data(contentsOf: resolved)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let pins = try #require(json["pins"] as? [[String: Any]])
    let identities = pins.compactMap { $0["identity"] as? String }

    #expect(identities.count >= 20, "Package.resolved を読めていない")
    let missing = identities.filter { !content.contains($0.lowercased()) }
    #expect(missing.isEmpty, "THIRD_PARTY_LICENSES.txt に載っていない依存: \(missing.joined(separator: "，"))")
  }

  @Test
  func loadThirdPartyLicensesTextReturnsNonEmptyAttribution() throws {
    let url = try #require(AppLicenses.bundledResourceURL(in: .main))
    let bundled = try String(contentsOf: url, encoding: .utf8)
    let loaded = AppLicenses.loadThirdPartyLicensesText(in: .main)

    #expect(!loaded.isEmpty)
    #expect(loaded == bundled)
  }

  @Test
  func settingsPaneIncludesLicensesInAppGroup() {
    #expect(SettingsPane.allCases.contains(.licenses))
    #expect(SettingsPane.licenses.group == .app)
  }
}
