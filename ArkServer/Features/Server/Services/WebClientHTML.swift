import CryptoKit
import Foundation
import OSLog

// 外観の改善に unslop（Damir Sokolovsky / @heydamir、CC BY 4.0）を参照: https://heydamir.design/unslop
/// ブラウザ用クライアント。
///
/// 中身（HTML・CSS・JS・マニフェスト）は `Resources/WebClient/` の通常のファイルとして管理し、
/// アプリのバンドルから読み込んで配信する。以前は 20 万文字の文字列として Swift に埋め込んでおり、
/// 構文ハイライトや静的解析、差分の確認が効かなかった。
///
/// iOS/Android 版と同じ「ホーム／ショート／アルバム」の3タブ構成で、
/// スマホ（下タブバー）と Mac（左サイドレール）でレイアウトを切り替える。
enum WebClientHTML {
    /// ブラウザに返す HTML（CSS と JS を埋め込んだ 1 枚のページ）。
    /// 1 枚にまとめて返すので、認証の前でも追加のリクエストが要らず、配信側のルートも増えない。
    static let page: String = {
        do {
            return try WebClientResources.loadPage()
        } catch {
            WebClientResources.logger.fault("Web クライアントを読み込めません: \(error.localizedDescription, privacy: .public)")
            return WebClientResources.fallbackPage(reason: error.localizedDescription)
        }
    }()

    /// ページに埋め込んだスクリプトのハッシュ（CSP の `script-src` に書く `sha256-` + Base64）。
    /// このハッシュと一致するスクリプトだけをブラウザに実行させ、
    /// 万一 HTML に紛れ込んだ `<script>` やイベント属性が実行されないようにする。
    static let scriptHash: String? = WebClientResources.scriptHash(ofPage: page)

    /// PWA のマニフェスト（JSON）。
    static let manifest: String = {
        do {
            return try WebClientResources.loadText(named: "manifest", extension: "webmanifest")
        } catch {
            WebClientResources.logger.fault("マニフェストを読み込めません: \(error.localizedDescription, privacy: .public)")
            return "{}"
        }
    }()
}

/// `Resources/WebClient/` のファイルを読み込んで 1 枚のページに組み立てる。
enum WebClientResources {
    enum LoadError: Error, LocalizedError, Equatable {
        case missingResource(String)
        case unreadable(String)
        case placeholderNotFound(String)

        var errorDescription: String? {
            switch self {
            case .missingResource(let name): return "リソース「\(name)」がアプリに同梱されていません。"
            case .unreadable(let name): return "リソース「\(name)」を読めません。"
            case .placeholderNotFound(let tag): return "index.html に「\(tag)」が 1 箇所だけ含まれていません。"
            }
        }
    }

    /// index.html の中で CSS と JS の場所を示すタグ。ブラウザで index.html を直接開いても、同じ階層のファイルが読み込まれる。
    static let stylesheetTag = #"<link rel="stylesheet" href="styles.css">"#
    static let scriptTag = #"<script src="client.js"></script>"#

    static let logger = Logger(subsystem: "hr.AllServerForMac", category: "WebClient")

    private final class BundleToken {}
    private static var bundle: Bundle { Bundle(for: BundleToken.self) }
    private static let subdirectory = "WebClient"

    static func loadPage(bundle: Bundle? = nil) throws -> String {
        let bundle = bundle ?? Self.bundle
        let html = try loadText(named: "index", extension: "html", bundle: bundle)
        let css = try loadText(named: "styles", extension: "css", bundle: bundle)
        let js = try loadText(named: "client", extension: "js", bundle: bundle)
        return try assemble(html: html, css: css, js: js)
    }

    /// タグを、CSS と JS を直接書いたタグに置き換えて、1 枚の HTML にする。
    /// 置き換える場所が 1 箇所に決まらないときは、間違ったページを返さずに失敗させる。
    static func assemble(html: String, css: String, js: String) throws -> String {
        guard html.components(separatedBy: stylesheetTag).count == 2 else { throw LoadError.placeholderNotFound(stylesheetTag) }
        guard html.components(separatedBy: scriptTag).count == 2 else { throw LoadError.placeholderNotFound(scriptTag) }
        return html
            .replacingOccurrences(of: stylesheetTag, with: "<style>\n\(trimmingTrailingNewlines(css))\n</style>")
            .replacingOccurrences(of: scriptTag, with: "<script>\n\(trimmingTrailingNewlines(js))\n</script>")
    }

    static func loadText(named name: String, extension fileExtension: String, bundle: Bundle? = nil) throws -> String {
        let bundle = bundle ?? Self.bundle
        // フォルダ構造のまま同梱される場合と、平らに同梱される場合の両方を探す。
        guard let url = bundle.url(forResource: name, withExtension: fileExtension, subdirectory: subdirectory)
            ?? bundle.url(forResource: name, withExtension: fileExtension) else {
            throw LoadError.missingResource("\(name).\(fileExtension)")
        }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            throw LoadError.unreadable("\(name).\(fileExtension)")
        }
        return text
    }

    /// ページに埋め込まれたスクリプトの中身（`<script>` と `</script>` の間。ブラウザがハッシュを取る文字列そのもの）。
    /// 埋め込みが 1 つに決まらないときは nil。
    static func inlineScript(inPage page: String) -> String? {
        guard page.components(separatedBy: "<script>").count == 2,
              let open = page.range(of: "<script>"),
              let close = page.range(of: "</script>", range: open.upperBound..<page.endIndex) else { return nil }
        return String(page[open.upperBound..<close.lowerBound])
    }

    /// CSP で使うスクリプトのハッシュ（`sha256-` + Base64）。スクリプトが無い（読み込み失敗のページなど）ときは nil。
    static func scriptHash(ofPage page: String) -> String? {
        guard let script = inlineScript(inPage: page) else { return nil }
        return "sha256-" + Data(SHA256.hash(data: Data(script.utf8))).base64EncodedString()
    }

    /// 読み込みに失敗したときに返す、原因だけを示す最小のページ（白紙のままにしない）。
    static func fallbackPage(reason: String) -> String {
        let escaped = reason
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!DOCTYPE html>
        <html lang="ja"><head><meta charset="UTF-8"><title>Ark Server</title></head>
        <body><h1>Web クライアントを表示できません</h1>
        <p>\(escaped)</p>
        <p>アプリを再インストールしてください。</p></body></html>
        """
    }

    private static func trimmingTrailingNewlines(_ text: String) -> String {
        var result = Substring(text)
        while result.last == "\n" { result = result.dropLast() }
        return String(result)
    }
}
