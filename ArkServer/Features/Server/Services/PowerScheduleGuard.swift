import Foundation

/// `pmset repeat` の電源スケジュールを，ArkServer が設定したものと，利用者がほかに設定したものとに見分ける．
///
/// `pmset repeat cancel` は，繰り返しのイベントをすべて消してしまう（種類を選んで消せない）．
/// ArkServer が設定したものだけが残っているときに限って解除し，ほかのイベントがあれば触らない．
enum PowerScheduleGuard {
    /// 解除してよいかの判断．
    enum CancelDecision: Equatable {
        /// 繰り返しのイベントが無い（管理者のパスワードを求める必要もない）
        case nothingToCancel
        /// ArkServer のイベントだけが残っている
        case cancelOurs
        /// ArkServer のものではないイベントがある（その内容）
        case keepForeign([String])
    }

    private static let repeatingHeader = "Repeating power events:"

    /// `pmset -g sched` の出力から，「Repeating power events:」の欄にある行（前後の空白を除いたもの）を取り出す．
    /// 「Scheduled power events:」の欄は，ほかのアプリが一度だけ入れる起床予約で，`repeat cancel` では消えないので含めない．
    static func repeatingEvents(fromSchedOutput output: String) -> [String] {
        var events: [String] = []
        var inRepeatingSection = false
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(repeatingHeader) {
                inRepeatingSection = true
                continue
            }
            // 別の見出し（「…:」で終わる行）で欄が変わる
            if line.hasSuffix(":") {
                inRepeatingSection = false
                continue
            }
            if inRepeatingSection, !line.isEmpty { events.append(line) }
        }
        return events
    }

    /// 設定の前後の差から，ArkServer が加えた行を求める．
    /// - Parameters:
    ///   - before: 設定する前の繰り返しイベント
    ///   - after: 設定した後の繰り返しイベント
    ///   - previouslyOwned: 以前に記録した ArkServer の行（同じ内容で設定し直したとき，差が出ないため引き継ぐ）
    static func ownedEvents(before: [String], after: [String], previouslyOwned: [String]) -> [String] {
        let added = after.filter { !before.contains($0) }
        let kept = previouslyOwned.filter { after.contains($0) }
        var result: [String] = []
        for line in added + kept where !result.contains(line) { result.append(line) }
        return result
    }

    /// 解除してよいかを判断する．
    /// - Parameters:
    ///   - current: いまの繰り返しイベント
    ///   - owned: ArkServer が設定したと記録している行
    ///   - legacyTimeHints: 記録が無い（このチェックを入れる前に設定した）ときの手がかり．起床の行で，この時刻を含むものだけを自分のものとみなす
    static func decideCancel(current: [String], owned: [String], legacyTimeHints: [String]) -> CancelDecision {
        guard !current.isEmpty else { return .nothingToCancel }
        let foreign = current.filter { line in
            if owned.contains(line) { return false }
            guard owned.isEmpty else { return true }
            return !isLegacyOwned(line, timeHints: legacyTimeHints)
        }
        return foreign.isEmpty ? .cancelOurs : .keepForeign(foreign)
    }

    /// 以前の版が設定した行かどうか．起床の行で，設定した時刻（12 時間表記・24 時間表記のどちらでも）を含むもの．
    private static func isLegacyOwned(_ line: String, timeHints: [String]) -> Bool {
        let lowercased = line.lowercased()
        guard lowercased.hasPrefix("wake") else { return false }
        return timeHints.contains { containsTime(lowercased, hint: $0.lowercased()) }
    }

    /// 時刻の表記を含むか．直前が数字のとき（「1:58pm」が「11:58pm」の一部に当たる場合）は含まないとみなす．
    private static func containsTime(_ text: String, hint: String) -> Bool {
        var searchStart = text.startIndex
        while let range = text.range(of: hint, range: searchStart..<text.endIndex) {
            let precededByDigit = range.lowerBound > text.startIndex
                && text[text.index(before: range.lowerBound)].isNumber
            if !precededByDigit { return true }
            searchStart = range.upperBound
        }
        return false
    }

    /// 起床の時刻（時・分）から，`pmset -g sched` に現れうる時刻表記を作る（例: 8:58AM，08:58，8:58）．
    static func timeHints(hour: Int, minute: Int) -> [String] {
        let twelveHour = hour % 12 == 0 ? 12 : hour % 12
        let meridiem = hour < 12 ? "AM" : "PM"
        let mm = String(format: "%02d", minute)
        return [
            "\(twelveHour):\(mm)\(meridiem)",
            "\(twelveHour):\(mm) \(meridiem)",
            String(format: "%02d:%@", hour, mm),
        ]
    }
}
