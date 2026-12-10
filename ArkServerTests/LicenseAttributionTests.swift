import Foundation
import Testing
@testable import ArkServer

@Suite(.serialized)
struct LicenseAttributionTests {
  @Test
  func bundledThirdPartyLicensesFileExistsAndIncludesSwifterFullText() throws {
    let url = try #require(AppLicenses.bundledResourceURL(in: .main))
    let content = try String(contentsOf: url, encoding: .utf8)

    #expect(content.contains("Swifter"))
    #expect(content.contains("Damian Kołakowski"))
    #expect(content.contains("BSD-3-Clause"))
    #expect(content.contains("Redistribution and use in source and binary forms"))
    #expect(content.contains("THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS"))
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
