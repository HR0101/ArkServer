// ArkServerTests/WebClientTypeScriptContractTests.swift

import Foundation
import Testing
@testable import ArkServer

struct WebClientTypeScriptContractTests {
    @Test func typeScriptProjectIncludesStrictAPIContractsAndJSBundleRemainsValid() throws {
        let page = try WebClientResources.loadPage()
        #expect(page.contains("\"use strict\";"))
        let hash = try #require(WebClientHTML.scriptHash)
        #expect(!hash.isEmpty)
    }
}
