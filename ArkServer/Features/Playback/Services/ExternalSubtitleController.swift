import AppKit
import Foundation
import MediaServerKit
import Observation
import OSLog
import UniformTypeIdentifiers

/// 字幕ファイル 1 つ分の選択肢。
struct ExternalSubtitleFile: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var displayName: String { url.lastPathComponent }
}

/// 動画の隣にある（または手で選んだ）外部字幕ファイル（.srt / .vtt）を読み，再生位置に合わせて出す。
///
/// 動画に埋め込まれた字幕（`AVMediaSelectionGroup`）とは別の仕組みで，重ねて表示する。
/// 読めない・大きすぎるファイルは，エラーを出して字幕なしのまま再生を続ける。
@Observable
final class ExternalSubtitleController {
    /// 選べる字幕ファイル（動画の隣で見つけたものと，手で選んだもの）。
    private(set) var files: [ExternalSubtitleFile] = []
    /// 選択中の字幕ファイル。nil はオフ。
    private(set) var selected: ExternalSubtitleFile?
    /// 選択中の字幕の中身（開始の昇順）。
    private(set) var cues: [SubtitleCue] = []
    /// 読み込みに失敗したときの案内。
    private(set) var errorMessage: String?

    /// 動画ごとの選択を覚える UserDefaults のキー。値は `動画ID → 字幕ファイルのパス`（オフは空文字）。
    static let choicesKey = "externalSubtitleChoices"
    /// 覚えておく動画の上限（これを超えたら古い記録を捨てる代わりに，全部を消して作り直す）。
    static let maxRememberedChoices = 2_000

    // 画面が読まない内部の状態は，変更を追跡しない（#109）．deinit からも触る．
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var currentVideoID: UUID?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    deinit {
        loadTask?.cancel()
    }

    // MARK: - 動画が変わったとき

    /// 動画が変わったときに呼ぶ。隣の字幕ファイルを探し，覚えている選択か，見つけた先頭を読み込む。
    /// - Parameters:
    ///   - siblingVideoURL: 動画の元のファイル（取り込み時にコピーした動画では nil。隣のフォルダを探せないため）。
    func prepare(for video: VideoItem, siblingVideoURL: URL?) {
        loadTask?.cancel()
        currentVideoID = video.id
        files = []
        selected = nil
        cues = []
        errorMessage = nil

        let remembered = rememberedChoice(for: video.id)
        let videoID = video.id
        loadTask = Task { [weak self] in
            let found = await Task.detached(priority: .utility) {
                Self.discoverSiblings(of: siblingVideoURL)
            }.value
            guard !Task.isCancelled, let self, self.currentVideoID == videoID else { return }

            var choices = found.map(ExternalSubtitleFile.init(url:))
            // 手で選んだ字幕（別のフォルダにあるもの）も，選択肢に残す。
            if case .file(let path) = remembered {
                let rememberedURL = URL(fileURLWithPath: path)
                if !choices.contains(where: { $0.url == rememberedURL }),
                   FileManager.default.fileExists(atPath: rememberedURL.path) {
                    choices.append(ExternalSubtitleFile(url: rememberedURL))
                }
            }
            self.files = choices

            switch remembered {
            case .off:
                break
            case .file(let path):
                if let match = choices.first(where: { $0.url.path == path }) { await self.load(match, videoID: videoID) }
            case .none:
                // 覚えが無ければ，隣で見つけた先頭（言語なし → 日本語 → 英語の順）を出す。
                if let first = choices.first { await self.load(first, videoID: videoID) }
            }
        }
    }

    /// 動画を閉じたときの後始末。
    func reset() {
        loadTask?.cancel()
        currentVideoID = nil
        files = []
        selected = nil
        cues = []
        errorMessage = nil
    }

    // MARK: - 選択

    /// メニューからの選択。`nil` は「オフ」。
    func select(_ file: ExternalSubtitleFile?) {
        loadTask?.cancel()
        errorMessage = nil
        guard let videoID = currentVideoID else { return }
        guard let file else {
            selected = nil
            cues = []
            remember(.off, for: videoID)
            return
        }
        loadTask = Task { [weak self] in
            await self?.load(file, videoID: videoID)
        }
    }

    /// 「字幕ファイルを選ぶ…」。ファイル選択ダイアログを開く。
    func chooseFile() {
        guard currentVideoID != nil else { return }
        let panel = NSOpenPanel()
        panel.title = "字幕ファイルを選ぶ"
        panel.prompt = "選ぶ"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = SubtitleLocator.extensions.compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let file = ExternalSubtitleFile(url: url)
        if !files.contains(file) { files.append(file) }
        select(file)
    }

    // MARK: - 表示

    /// いまの再生位置に出す字幕（重なっていれば改行でつなぐ）。無ければ nil。
    func text(at time: TimeInterval) -> String? {
        guard selected != nil else { return nil }
        let active = SubtitleParser.activeCues(at: time, in: cues)
        guard !active.isEmpty else { return nil }
        // 開始が遅い順に返るので，読む順（先に始まったものが上）へ並べ直す。
        return active.reversed().map(\.text).joined(separator: "\n")
    }

    // MARK: - 読み込み

    private func load(_ file: ExternalSubtitleFile, videoID: UUID) async {
        let result = await Task.detached(priority: .utility) {
            Self.readCues(at: file.url)
        }.value
        guard !Task.isCancelled, currentVideoID == videoID else { return }

        switch result {
        case .success(let loaded):
            selected = file
            cues = loaded
            errorMessage = nil
            remember(.file(file.url.path), for: videoID)
        case .failure(let failure):
            // 読めなかった字幕は選択しない。覚えている選択もそのままにする（ファイルが戻れば，次回また読める）。
            selected = nil
            cues = []
            errorMessage = failure.message
            AppLog.playback.error("外部字幕を読み込めませんでした: \(file.url.lastPathComponent, privacy: .public) \(failure.message, privacy: .public)")
        }
    }

    struct ReadFailure: Error {
        let message: String
    }

    /// 字幕ファイルを読んで，字幕の列にする。ディスクへ触れるので，メインスレッドの外で呼ぶ。
    nonisolated static func readCues(at url: URL) -> Result<[SubtitleCue], ReadFailure> {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        if let size, size > SubtitleParser.maxByteCount {
            return .failure(ReadFailure(message: "字幕ファイルが大きすぎます（5 MB まで）"))
        }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return .failure(ReadFailure(message: "字幕ファイルを開けませんでした"))
        }
        guard let text = SubtitleParser.decode(data) else {
            return .failure(ReadFailure(message: "字幕ファイルの文字コードを読み取れませんでした"))
        }
        let cues = SubtitleParser.parse(text)
        guard !cues.isEmpty else {
            return .failure(ReadFailure(message: "字幕が見つかりませんでした（SRT / WebVTT 形式を読めます）"))
        }
        return .success(cues)
    }

    /// 動画と同じフォルダから，対応する字幕ファイルを探す。ディスクへ触れるので，メインスレッドの外で呼ぶ。
    nonisolated static func discoverSiblings(of videoURL: URL?) -> [URL] {
        guard let videoURL else { return [] }
        let directory = videoURL.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return [] }
        return SubtitleLocator
            .candidates(forVideoFileName: videoURL.lastPathComponent, in: names)
            .map { directory.appendingPathComponent($0) }
    }

    // MARK: - 選択の記憶

    enum RememberedChoice: Equatable {
        case off
        case file(String)
    }

    private func rememberedChoice(for videoID: UUID) -> RememberedChoice? {
        guard let value = (defaults.dictionary(forKey: Self.choicesKey) as? [String: String])?[videoID.uuidString] else {
            return nil
        }
        return value.isEmpty ? .off : .file(value)
    }

    private func remember(_ choice: RememberedChoice, for videoID: UUID) {
        var choices = (defaults.dictionary(forKey: Self.choicesKey) as? [String: String]) ?? [:]
        if choices.count >= Self.maxRememberedChoices { choices.removeAll() }
        switch choice {
        case .off: choices[videoID.uuidString] = ""
        case .file(let path): choices[videoID.uuidString] = path
        }
        defaults.set(choices, forKey: Self.choicesKey)
    }
}
