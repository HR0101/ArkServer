import Foundation
import Testing
@testable import ArkServer

/// Web クライアント（`Resources/WebClient/`）の同梱と組み立ての確認。
/// 同梱漏れや、タグの書き間違いは、配布前にここで検知する。
struct WebClientResourcesTests {
  @Test func bundledPageIsAssembledIntoASingleDocument() throws {
    let page = try WebClientResources.loadPage()

    #expect(page.hasPrefix("<!DOCTYPE html>"))
    #expect(page.contains("</html>"))
    // 外部ファイルを指すタグは残らず，CSS と JS が埋め込まれている
    #expect(!page.contains(WebClientResources.stylesheetTag))
    #expect(!page.contains(WebClientResources.scriptTag))
    #expect(page.components(separatedBy: "<style>\n").count == 2)
    #expect(page.components(separatedBy: "<script>\n").count == 2)
    #expect(page.contains("\"use strict\";"))
    #expect(page.contains(":root {"))
    // 認証前のログイン画面が最初のリクエストだけで描画できる（追加の取得が要らない）
    #expect(!page.contains("src=\"client.js\""))
    #expect(!page.contains("href=\"styles.css\""))
  }

  @Test func pageAndManifestAreServedFromTheBundleNotTheFallback() throws {
    #expect(WebClientHTML.page == (try WebClientResources.loadPage()))
    #expect(!WebClientHTML.page.contains("Web クライアントを表示できません"))
  }

  @Test func manifestIsValidAndPointsAtTheServedIcon() throws {
    let data = Data(WebClientHTML.manifest.utf8)
    let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["name"] as? String == "Ark Server")
    #expect(json["start_url"] as? String == "/#home")
    let icons = try #require(json["icons"] as? [[String: Any]])
    #expect(icons.first?["src"] as? String == "/pwa-icon.png")
  }

  @Test func assembleReplacesEachTagExactlyOnceAndKeepsContentVerbatim() throws {
    let html = "<head>\n\(WebClientResources.stylesheetTag)\n</head>\n<body>\n\(WebClientResources.scriptTag)\n</body>\n"
    let page = try WebClientResources.assemble(html: html, css: "a { color: red; }\n", js: "const x = '</b>' + `${1}`;\n\n")
    #expect(page == "<head>\n<style>\na { color: red; }\n</style>\n</head>\n<body>\n<script>\nconst x = '</b>' + `${1}`;\n</script>\n</body>\n")
  }

  @Test func assembleFailsInsteadOfReturningAWrongPage() {
    let both = "\(WebClientResources.stylesheetTag)\(WebClientResources.scriptTag)"
    #expect(throws: WebClientResources.LoadError.placeholderNotFound(WebClientResources.stylesheetTag)) {
      try WebClientResources.assemble(html: WebClientResources.scriptTag, css: "", js: "")
    }
    #expect(throws: WebClientResources.LoadError.placeholderNotFound(WebClientResources.scriptTag)) {
      try WebClientResources.assemble(html: WebClientResources.stylesheetTag, css: "", js: "")
    }
    // 同じタグが 2 つあると，どちらに入れるか決まらない
    #expect(throws: WebClientResources.LoadError.placeholderNotFound(WebClientResources.stylesheetTag)) {
      try WebClientResources.assemble(html: both + WebClientResources.stylesheetTag, css: "", js: "")
    }
    #expect(throws: WebClientResources.LoadError.placeholderNotFound(WebClientResources.scriptTag)) {
      try WebClientResources.assemble(html: both + WebClientResources.scriptTag, css: "", js: "")
    }
  }

  @Test func missingResourceIsReportedByName() {
    #expect(throws: WebClientResources.LoadError.missingResource("nope.txt")) {
      try WebClientResources.loadText(named: "nope", extension: "txt")
    }
  }

  @Test func fallbackPageExplainsTheProblemAndEscapesTheReason() {
    let page = WebClientResources.fallbackPage(reason: "<script>alert(1)</script>")
    #expect(page.contains("Web クライアントを表示できません"))
    #expect(!page.contains("<script>"))
    #expect(page.contains("&lt;script&gt;"))
  }
}
