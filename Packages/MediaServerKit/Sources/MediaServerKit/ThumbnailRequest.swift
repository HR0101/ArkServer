import Foundation

/// `GET /thumbnail/:id?time=` の時刻パラメータを安全な値にする．
/// 任意の小数を受け付けると，リクエストごとに別ファイルが作られてディスクを埋められるため，
/// 有限・非負の値だけを受け付け，一定間隔に丸めて，動画の長さを超えないようにする．
public enum ThumbnailRequest {
    /// 時刻を丸める間隔（秒）．
    public static let timeStepSeconds: Double = 1

    /// 時刻に使える上限（秒）．長さが不明なときの安全弁（24 時間）．
    public static let maxSeconds: Double = 86_400

    /// 時刻パラメータの文字列を検証して返す．
    /// - Returns: 丸めたあとの秒数．`nil` は「時刻指定なし」（パラメータが無い場合）．
    ///   不正な値（NaN・無限大・負数・数値でない文字列）のときは `.invalid`．
    public enum ParsedTime: Equatable {
        case none
        case seconds(Double)
        case invalid
    }

    public static func parseTime(_ rawValue: String?, duration: TimeInterval) -> ParsedTime {
        guard let rawValue else { return .none }
        guard let value = Double(rawValue), value.isFinite, value >= 0 else { return .invalid }
        // 長さが 0 以下や不明（NaN）のときは，安全弁の上限だけで制限する．
        let limit = (duration.isFinite && duration > 0) ? min(duration, maxSeconds) : maxSeconds
        let stepped = (value / timeStepSeconds).rounded(.down) * timeStepSeconds
        return .seconds(min(stepped, limit.rounded(.down)))
    }

    /// キャッシュのファイル名に使うミリ秒．丸めたあとの有限な値だけを受け取る．
    public static func milliseconds(of seconds: Double) -> Int {
        Int((seconds * 1_000).rounded())
    }
}

/// 時刻付きサムネイル（`<id>_t<ミリ秒>.jpg`）のキャッシュに上限を設ける．
/// 古いものから消すので，上限を超えても最近見たものは残る．
public enum ThumbnailCachePruner {
    /// 時刻付きサムネイルのファイル名の目印．
    private static let timedMarker = "_t"

    /// 時刻付きサムネイルだけを数え，`maxCount` を超えた分を更新日時の古い順に消す．
    /// - Returns: 消したファイル数．
    @discardableResult
    public static func pruneTimedThumbnails(in directory: URL, maxCount: Int, fileManager: FileManager = .default) -> Int {
        guard maxCount >= 0,
              let urls = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else { return 0 }

        let timed = urls.filter { isTimedThumbnail($0.lastPathComponent) }
        guard timed.count > maxCount else { return 0 }

        let sorted = timed.map { url -> (URL, Date) in
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return (url, date)
        }.sorted { $0.1 < $1.1 }

        var removed = 0
        for (url, _) in sorted.prefix(timed.count - maxCount) {
            if (try? fileManager.removeItem(at: url)) != nil { removed += 1 }
        }
        return removed
    }

    /// 「UUID_t1234.jpg」の形かどうか．`_fit` や `_original` は対象外．
    static func isTimedThumbnail(_ fileName: String) -> Bool {
        guard fileName.hasSuffix(".jpg"), let range = fileName.range(of: timedMarker, options: .backwards) else { return false }
        let digits = fileName[range.upperBound..<fileName.index(fileName.endIndex, offsetBy: -4)]
        return !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }
}
