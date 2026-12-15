import Darwin
import Foundation

/// DNS Rebinding と CSRF を防ぐための Host / Origin 検証．
/// 通信は平文 HTTP の LAN 専用なので，「LAN 内の名前」で呼ばれたリクエストだけを通す．
public enum RequestGuard {
    /// 常に許可するホスト名の末尾（mDNS / ローカル用）．
    private static let localSuffixes = [".local", ".localhost"]

    /// Host ヘッダーを検証する．
    /// - 許可: IP アドレス（IPv4 / IPv6），`localhost`，ドットを含まない単一ラベル（例 `mymac`），
    ///   `*.local`，`extraAllowedHosts` に含まれる名前．
    /// - 不許可: 上記以外の「ドメイン名」．DNS Rebinding では攻撃者のドメインが Host に入る．
    /// - Host が無い場合（HTTP/1.0 の素朴なクライアント）は許可する．攻撃者のページ経由では必ず付く．
    public static func isAllowedHost(_ hostHeader: String?, extraAllowedHosts: Set<String> = []) -> Bool {
        guard let hostHeader, !hostHeader.isEmpty else { return true }
        guard let host = splitAuthority(hostHeader)?.host else { return false }
        return isAllowedHostName(host, extraAllowedHosts: extraAllowedHosts)
    }

    /// Origin ヘッダーを検証する．ヘッダーが無ければ（ネイティブアプリ・同一オリジンの GET）許可する．
    /// ある場合は，Origin の host:port が Host ヘッダーと一致する「同一オリジン」だけを許可する．
    public static func isSameOrigin(_ originHeader: String?, hostHeader: String?) -> Bool {
        guard let originHeader, !originHeader.isEmpty else { return true }
        guard let hostHeader, !hostHeader.isEmpty else { return false }
        guard let url = URL(string: originHeader),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let originHost = url.host?.lowercased() else { return false }
        // Origin は「スキーム://ホスト[:ポート]」だけで，パスなどは持たない．
        guard url.path.isEmpty || url.path == "/", url.query == nil, url.fragment == nil, url.user == nil else { return false }
        guard let hostParts = splitAuthority(hostHeader) else { return false }

        let defaultPort = scheme == "https" ? 443 : 80
        let originPort = url.port ?? defaultPort
        let hostPort = hostParts.port ?? defaultPort
        return normalizedHost(originHost) == normalizedHost(hostParts.host) && originPort == hostPort
    }

    // MARK: - ?pin= クエリ（#95 の段階 1: メディア取得だけに限る）

    /// `?pin=` クエリでの認証を受け付けてよいリクエストか．
    /// クエリの PIN は履歴・プロキシ・ログに残りうるため，原則はヘッダーか `HttpOnly` Cookie で認証する．
    /// ただし，配布済みの iPhone アプリ（VideoPlayer）は，AsyncImage / AVPlayer で画像・動画を取るときに
    /// `?pin=` を付けており，ここを全廃すると，更新した Mac に古い iPhone アプリからつながらなくなる．
    /// そのため，#95 の段階 1 として，ヘッダーを付けられない取得（`GET /thumbnail/:id` と `GET /video/:id`）だけを許し，
    /// 削除・移動・アップロードなど状態を変える経路や，その他の API では受け付けない．
    /// 全廃（段階 3）は，本番の iPhone アプリが Cookie 認証の版になったのを確かめてから，別のリリースで行う．
    public static func allowsPINInQuery(method: String, path: String) -> Bool {
        guard method.uppercased() == "GET" else { return false }
        let pathOnly = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? path
        let parts = pathOnly.split(separator: "/", omittingEmptySubsequences: false)
        // 「/thumbnail/<id>」と「/video/<id>」は，先頭が空の 3 要素（"", 名前, id）になる．
        guard parts.count == 3, parts[0].isEmpty, !parts[2].isEmpty else { return false }
        return parts[1] == "thumbnail" || parts[1] == "video"
    }

    // MARK: - 内部処理

    private static func isAllowedHostName(_ host: String, extraAllowedHosts: Set<String>) -> Bool {
        let name = normalizedHost(host)
        if name.isEmpty { return false }
        if isIPAddress(name) { return true }
        if name == "localhost" { return true }
        if !name.contains(".") { return true }
        if localSuffixes.contains(where: { name.hasSuffix($0) }) { return true }
        return extraAllowedHosts.contains { normalizedHost($0) == name }
    }

    /// 小文字にし，末尾のドット（FQDN 表記）を取り除く．
    private static func normalizedHost(_ host: String) -> String {
        var name = host.lowercased()
        if name.hasSuffix(".") { name.removeLast() }
        return name
    }

    /// 「host」「host:port」「[v6]」「[v6]:port」を host と port に分ける．
    private static func splitAuthority(_ authority: String) -> (host: String, port: Int?)? {
        let value = authority.trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("[") {
            guard let close = value.firstIndex(of: "]") else { return nil }
            let host = String(value[value.index(after: value.startIndex)..<close])
            let rest = value[value.index(after: close)...]
            if rest.isEmpty { return (host, nil) }
            guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()) else { return nil }
            return (host, port)
        }
        let pieces = value.split(separator: ":", omittingEmptySubsequences: false)
        switch pieces.count {
        case 1:
            return (String(pieces[0]), nil)
        case 2:
            guard let port = Int(pieces[1]) else { return nil }
            return (String(pieces[0]), port)
        default:
            return nil
        }
    }

    private static func isIPAddress(_ host: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        let zoneStripped = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
        return inet_pton(AF_INET, zoneStripped, &v4) == 1 || inet_pton(AF_INET6, zoneStripped, &v6) == 1
    }
}
