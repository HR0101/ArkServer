import Foundation
import Testing

/// docs/api.md と，実装したルートのずれを検出する(#108)。
///
/// 実装側は Hummingbird のルート登録(`router.get("x")`，`group.post("x")` など)をソースから拾い，
/// ドキュメント側は docs/api.md の表から拾って突き合わせる。
/// - ドキュメントにあるルートは，実装にある(タイプミスや，消したルートの書き残しを検出)
/// - 実装にあるルートは，ドキュメントにあるか，下の「未記載の既知ルート」に入っている
///   (新しいルートを足したのに，ドキュメントを更新し忘れることを検出)
/// - 「未記載の既知ルート」は，いまもドキュメントに無いものだけを残す
///   (ドキュメントに書いたら，一覧から外さないと失敗するので，一覧が古くならない)
struct APIDocsDriftTests {
  /// ルート 1 件。パスは先頭を `/` にそろえる。
  private struct Route: Hashable, CustomStringConvertible {
    let method: String
    let path: String
    var description: String { "\(method) \(path)" }
  }

  /// docs/api.md に書かれていない，いまも実装にあるルート。
  /// 新しいルートを足すときは，まず docs/api.md に書く。どうしても後回しにするときだけ，ここへ足す。
  /// 書いたら，ここから外す(外さないと，一覧が古いと検出して失敗する)。
  private static let knownUndocumented: Set<String> = []

  private static let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  /// ルートを登録しているソース。ここに無い場所で登録を増やしたときは，足す。
  private static let routeSources = [
    "ArkServer/Features/Server/Hummingbird/HummingbirdServerEngine.swift",
    "ArkServer/Features/Server/Hummingbird/HBLibraryRoutes.swift",
    "ArkServer/Features/Server/Hummingbird/HBCompanionRoutes.swift",
    "ArkServer/Features/Server/Hummingbird/HBRemoteVariantRoutes.swift",
    "ArkServer/Features/Server/Hummingbird/HBMediaRoutes.swift"
  ]

  private static func read(_ relativePath: String) throws -> String {
    try String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
  }

  /// `router.get("x")` / `group.post("x")` の形の登録を拾う(router・group・standard・destructive のいずれか)。
  private static func implementedRoutes() throws -> Set<Route> {
    let pattern = try NSRegularExpression(pattern: #"\b(?:router|group|standard|destructive)\.(get|post|put|delete|head)\(\s*"([^"]+)""#)
    var routes = Set<Route>()
    for source in routeSources {
      let text = try read(source)
      let range = NSRange(text.startIndex..., in: text)
      for match in pattern.matches(in: text, range: range) {
        guard let methodRange = Range(match.range(at: 1), in: text),
              let pathRange = Range(match.range(at: 2), in: text) else { continue }
        let path = String(text[pathRange])
        routes.insert(Route(method: String(text[methodRange]).uppercased(), path: path.hasPrefix("/") ? path : "/" + path))
      }
    }
    return routes
  }

  /// docs/api.md の表の行(`| GET | `/path?q=…` | 説明 |`)を拾う。クエリは外す。
  private static func documentedRoutes() throws -> Set<Route> {
    let pattern = try NSRegularExpression(pattern: #"^\|\s*(GET|POST|PUT|DELETE|HEAD)\s*\|\s*`([^`]+)`"#, options: .anchorsMatchLines)
    let text = try read("docs/api.md")
    let range = NSRange(text.startIndex..., in: text)
    var routes = Set<Route>()
    for match in pattern.matches(in: text, range: range) {
      guard let methodRange = Range(match.range(at: 1), in: text),
            let pathRange = Range(match.range(at: 2), in: text) else { continue }
      let path = String(text[pathRange]).split(separator: "?", maxSplits: 1).first.map(String.init) ?? ""
      routes.insert(Route(method: String(text[methodRange]), path: path))
    }
    return routes
  }

  /// ドキュメントの 1 行が，実装のどれかに当たるか。HEAD は GET と同じ経路で自動的に答えるので，GET があれば当たる。
  private static func isImplemented(_ documented: Route, in implemented: Set<Route>) -> Bool {
    if documented.method == "HEAD" { return implemented.contains(Route(method: "GET", path: documented.path)) }
    return implemented.contains(documented)
  }

  /// 実装の 1 件が，ドキュメントに書かれているか。
  private static func isDocumented(_ implemented: Route, in documented: Set<Route>) -> Bool {
    documented.contains(implemented)
  }

  @Test func theParsersFindTheRoutesTheyAreMeantToFind() throws {
    // 正規表現が壊れて，何も拾えないまま通ってしまうのを防ぐ
    let implemented = try Self.implementedRoutes()
    let documented = try Self.documentedRoutes()
    #expect(implemented.count >= 25)
    #expect(documented.count >= 10)
    #expect(implemented.contains(Route(method: "POST", path: "/login")))
    #expect(implemented.contains(Route(method: "DELETE", path: "/video/:id/proxy")))
    #expect(implemented.contains(Route(method: "GET", path: "/video/:id")))
    #expect(implemented.contains(Route(method: "PUT", path: "/sync")))
    #expect(documented.contains(Route(method: "POST", path: "/login")))
    // クエリの付いた記載は，パスだけにそろえる
    #expect(documented.contains(Route(method: "GET", path: "/video/:id")))
  }

  @Test func everyDocumentedRouteExistsInTheImplementation() throws {
    let implemented = try Self.implementedRoutes()
    let missing = try Self.documentedRoutes()
      .filter { !Self.isImplemented($0, in: implemented) }
      .map(\.description)
      .sorted()
    #expect(missing.isEmpty, "docs/api.md にあるが，実装に無いルート: \(missing.joined(separator: "，"))")
  }

  @Test func everyImplementedRouteIsDocumentedOrKnownToBeUndocumented() throws {
    let documented = try Self.documentedRoutes()
    let undocumented = try Self.implementedRoutes()
      .filter { !Self.isDocumented($0, in: documented) }
      .map(\.description)
      .filter { !Self.knownUndocumented.contains($0) }
      .sorted()
    #expect(
      undocumented.isEmpty,
      "実装にあるが，docs/api.md にも「未記載の既知ルート」にも無いルート: \(undocumented.joined(separator: "，"))。docs/api.md に書いてください"
    )
  }

  @Test func theKnownUndocumentedListHasNoStaleEntries() throws {
    let implemented = try Self.implementedRoutes()
    let documented = try Self.documentedRoutes()
    let stale = Self.knownUndocumented.filter { entry in
      let parts = entry.split(separator: " ", maxSplits: 1).map(String.init)
      guard parts.count == 2 else { return true }
      let route = Route(method: parts[0], path: parts[1])
      // 実装に無くなった，または，ドキュメントに書かれたものは，一覧から外す
      return !implemented.contains(route) || Self.isDocumented(route, in: documented)
    }.sorted()
    #expect(stale.isEmpty, "「未記載の既知ルート」から外してください: \(stale.joined(separator: "，"))")
  }
}
