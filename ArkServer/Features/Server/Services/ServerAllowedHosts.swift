import Darwin
import Foundation

/// Host ヘッダーで許可する名前（DNS Rebinding 対策）。判定は MediaServerKit の `RequestGuard`、
/// ここは、この Mac のホスト名と、ユーザーが追加した名前を集める。
extension ServerViewModel {
    /// ユーザーが追加で許可するホスト名（カンマ区切り）を入れる UserDefaults のキー．
    /// 独自ドメインや Tailscale の名前などでアクセスするときに使う．
    static let extraAllowedHostsDefaultsKey = "extraAllowedHostNames"

    /// この Mac のホスト名と，ユーザーが追加した名前．
    /// `ProcessInfo.hostName` / `Host.current().names` は逆引きで固まることがあるため，`gethostname` を使う．
    static func extraAllowedHostNames() -> Set<String> {
        var names = Set<String>()
        var buffer = [CChar](repeating: 0, count: 256)
        if gethostname(&buffer, buffer.count - 1) == 0 {
            names.insert(String(cString: buffer).lowercased())
        }
        if let configured = UserDefaults.standard.string(forKey: extraAllowedHostsDefaultsKey) {
            for name in configured.split(separator: ",") {
                let trimmed = name.trimmingCharacters(in: .whitespaces).lowercased()
                if !trimmed.isEmpty { names.insert(trimmed) }
            }
        }
        return names
    }
}
