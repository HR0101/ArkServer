import CryptoKit
import Foundation
import MediaServerKit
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

  // MARK: - XSS 対策（#81）

  @Test func contentSecurityPolicyAllowsOnlyThePagesOwnScriptByHash() throws {
    let page = WebClientHTML.page
    let script = try #require(WebClientResources.inlineScript(inPage: page))
    let expected = "sha256-" + Data(SHA256.hash(data: Data(script.utf8))).base64EncodedString()
    #expect(WebClientHTML.scriptHash == expected)

    let policy = SecurityHeaderPolicy.contentSecurityPolicy(scriptHash: WebClientHTML.scriptHash)
    let directives = policy.components(separatedBy: "; ")
    let scriptSrc = try #require(directives.first { $0.hasPrefix("script-src ") })
    #expect(scriptSrc == "script-src 'self' '\(expected)'")
    #expect(!scriptSrc.contains("unsafe-inline"))
    #expect(!scriptSrc.contains("unsafe-eval"))
    #expect(!scriptSrc.contains("*"))
    // ほかの守りは変えない
    #expect(directives.contains("default-src 'self'"))
    #expect(directives.contains("object-src 'none'"))
    #expect(directives.contains("frame-ancestors 'none'"))
  }

  @Test func scriptHashFollowsTheScriptTextExactly() throws {
    let a = "<html><script>\nalert(1)\n</script></html>"
    let b = "<html><script>\nalert(2)\n</script></html>"
    #expect(WebClientResources.scriptHash(ofPage: a) != WebClientResources.scriptHash(ofPage: b))
    // 既知の値（`printf '\nalert(1)\n' | openssl dgst -sha256 -binary | base64`）
    #expect(WebClientResources.scriptHash(ofPage: a) == "sha256-" + Data(SHA256.hash(data: Data("\nalert(1)\n".utf8))).base64EncodedString())
    // スクリプトが 0 個や 2 個のページには，ハッシュを付けない（許可する対象が決まらない）
    #expect(WebClientResources.scriptHash(ofPage: "<html></html>") == nil)
    #expect(WebClientResources.scriptHash(ofPage: "<script>a</script><script>b</script>") == nil)
  }

  @Test func pageHasNoInlineEventHandlerAttributesOrJavascriptURLs() throws {
    // CSP が 'unsafe-inline' を許さないので，これらは動かない．書いてあっても気づけないため，ここで検知する．
    let page = WebClientHTML.page
    let handler = try NSRegularExpression(pattern: #"<[a-zA-Z][^>]*\son[a-z]+\s*="#)
    let range = NSRange(page.startIndex..., in: page)
    #expect(handler.numberOfMatches(in: page, range: range) == 0)
    #expect(!page.contains("javascript:"))
  }

  /// 利用者・サーバー由来になりうる値（ファイル名，アルバム名，メッセージなど）を，
  /// HTML の文字列へ `esc()` なしで連結していないか．目視の確認を補う簡易な検査．
  @Test func valuesFromOutsideAreEscapedWhenBuildingHTML() throws {
    let source = try WebClientResources.loadText(named: "client", extension: "js")
    let tag = try NSRegularExpression(pattern: #"['"]</?[a-zA-Z]"#)
    let literal = try NSRegularExpression(pattern: #"'(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*""#)
    let external = try NSRegularExpression(pattern: #"\.(?:filename|name|title|message|error|url|text|path|label|albumName|description)\b"#)

    var offenders: [String] = []
    for (index, line) in source.components(separatedBy: "\n").enumerated() {
      let all = NSRange(line.startIndex..., in: line)
      guard line.contains("+"), tag.firstMatch(in: line, range: all) != nil else { continue }
      // esc(...) の中は安全なので取り除き，文字列リテラルの中身も除いて，式の部分だけを見る
      var expression = Self.removingEscapedCalls(from: line)
      expression = literal.stringByReplacingMatches(
        in: expression, range: NSRange(expression.startIndex..., in: expression), withTemplate: "''")
      if external.firstMatch(in: expression, range: NSRange(expression.startIndex..., in: expression)) != nil {
        offenders.append("client.js:\(index + 1): \(line.trimmingCharacters(in: .whitespaces).prefix(100))")
      }
    }
    #expect(offenders.isEmpty, "esc() を通さずに HTML へ連結している値があります:\n\(offenders.joined(separator: "\n"))")
  }

  /// `esc(` から対応する `)` までを取り除く（括弧の入れ子を数える）。
  private static func removingEscapedCalls(from line: String) -> String {
    var result = ""
    var rest = Substring(line)
    while let start = rest.range(of: "esc(") {
      result += rest[rest.startIndex..<start.lowerBound]
      var depth = 1
      var cursor = start.upperBound
      while cursor < rest.endIndex, depth > 0 {
        if rest[cursor] == "(" { depth += 1 } else if rest[cursor] == ")" { depth -= 1 }
        cursor = rest.index(after: cursor)
      }
      rest = rest[cursor...]
    }
    return result + rest
  }
}

/// `client.js` の `el('…')` が取り出す id が、ページ（`index.html`）か、`client.js` の中で組み立てる HTML に必ずあることの確認。
/// `el` は、型検査（`strict`）では null ではなく要素として扱う。この前提が崩れると、`el` を呼んだ時点で
/// 画面が止まるので、書き間違いを配布前にここで検知する。
struct WebClientElementIDTests {
  /// `el('x')` / `elInput('x')` / `elSelect('x')` / `elButton('x')` の、文字列で書いた id。
  static func elementIDsUsedInScript(_ script: String) -> Set<String> {
    let pattern = #"\bel(?:Input|Select|Button)?\('([A-Za-z0-9_-]+)'\)"#
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
    let range = NSRange(script.startIndex..., in: script)
    var ids = Set<String>()
    for match in regex.matches(in: script, range: range) {
      if let idRange = Range(match.range(at: 1), in: script) { ids.insert(String(script[idRange])) }
    }
    return ids
  }

  static func declaresID(_ id: String, in text: String) -> Bool {
    // 属性(id="x")と，スクリプトで後から付ける(node.id = 'x')の両方を探す。
    text.contains("id=\"\(id)\"") || text.contains("id='\(id)'") || text.contains("id=\\\"\(id)\\\"")
      || text.contains(".id = '\(id)'") || text.contains(".id = \"\(id)\"")
  }

  @Test func scriptFindsTheIDsItReadsWithEl() {
    let script = "el('a-b'); elInput('c'); elSelect('d_e'); elButton('f'); el(variable); xel('g'); el('h' + 1);"
    #expect(Self.elementIDsUsedInScript(script) == ["a-b", "c", "d_e", "f"])
    #expect(Self.declaresID("x", in: "<div id=\"x\">"))
    #expect(Self.declaresID("x", in: "box.id = 'x';"))
    #expect(!Self.declaresID("x", in: "<div id=\"xy\"> box.id = 'xz';"))
  }

  @Test func everyIDReadWithElIsDeclaredInThePage() throws {
    let script = try WebClientResources.loadText(named: "client", extension: "js")
    let html = try WebClientResources.loadText(named: "index", extension: "html")
    let ids = Self.elementIDsUsedInScript(script)
    #expect(ids.count > 100, "id を読み取れていません: \(ids.count) 個")
    let missing = ids.filter { !Self.declaresID($0, in: html) && !Self.declaresID($0, in: script) }.sorted()
    #expect(missing.isEmpty, "index.html にない id を el() で取り出しています: \(missing)")
  }
}
