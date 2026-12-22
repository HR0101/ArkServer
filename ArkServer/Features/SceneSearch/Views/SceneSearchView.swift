// ArkServer/Features/SceneSearch/Views/SceneSearchView.swift

import SwiftUI
import Translation

/// 写っているものを言葉で探し，当たったシーンの時刻から再生する画面 (#130)．
///
/// 左のレールの「シーン検索」から開く．上の欄で索引づくり（ライブラリの動画の解析）を始め・止め，
/// ツールバーの検索欄で探す．結果の行を選ぶと，そのシーンの始まりから再生する．
///
/// 索引のラベルは英語なので，日本語の検索文は OS の翻訳（Translation フレームワーク．
/// 端末内で訳す）で英語にしてから探す．翻訳を使えないときは，よく使う語だけ辞書で探す．
struct SceneSearchView: View {
    @Bindable var viewModel: SceneSearchViewModel
    let dataManager: LibraryViewModel

    @Environment(PlaybackCoordinator.self) private var coordinator
    @State private var translationConfiguration: TranslationSession.Configuration?
    /// 訳してから探す検索文．訳し終えたら空にする．
    @State private var pendingTranslation: String?

    private let thumbnailSize = CGSize(width: 128, height: 72)

    var body: some View {
        VStack(spacing: 0) {
            indexPanel
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            Divider()
            resultsArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(
            text: $viewModel.query,
            placement: .toolbar,
            prompt: "写っているものを検索（例：海 夕日／dog beach）"
        )
        .onSubmit(of: .search) { submit() }
        .onChange(of: viewModel.query) { _, newValue in
            // 検索欄を空にしたら結果も片付ける．
            if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                viewModel.search(originalText: "", englishText: nil, dataManager: dataManager)
            }
        }
        .translationTask(translationConfiguration) { session in
            guard let text = pendingTranslation else { return }
            pendingTranslation = nil
            let english: String?
            do {
                english = try await session.translate(text).targetText
            } catch {
                // 翻訳の言語データを入れていない・断られたときは，辞書の語だけで探す．
                english = nil
            }
            viewModel.search(originalText: text, englishText: english, dataManager: dataManager)
        }
        .onAppear {
            viewModel.prepare(dataManager: dataManager, playbackCoordinator: coordinator)
        }
    }

    private func submit() {
        let text = viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if SceneQueryParser.containsJapanese(text) {
            pendingTranslation = text
            if translationConfiguration == nil {
                translationConfiguration = TranslationSession.Configuration(
                    source: Locale.Language(identifier: "ja"),
                    target: Locale.Language(identifier: "en")
                )
            } else {
                // 同じ設定のまま訳し直すときは invalidate で translationTask を呼び直させる．
                translationConfiguration?.invalidate()
            }
        } else {
            viewModel.search(originalText: text, englishText: text, dataManager: dataManager)
        }
    }

    // MARK: - 索引の欄

    private var indexPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Label("索引", systemImage: "square.stack.3d.up")
                    .font(.appHeadline)
                if viewModel.isLoaded {
                    Text("解析済み \(viewModel.indexedVideoCount) / \(viewModel.targetVideoCount) 本・\(viewModel.sceneCount) シーン")
                        .font(.appBody.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                    Text("索引を読み込み中…")
                        .font(.appBody)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                indexButton
            }

            if viewModel.isIndexing {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: viewModel.runProgress, total: 1.0)
                        .progressViewStyle(.linear)
                        .accessibilityLabel("解析の進み具合")
                        .accessibilityValue("\(Int(viewModel.runProgress * 100))パーセント")
                    HStack(spacing: 8) {
                        if viewModel.isPausedForPlayback {
                            Label("再生中は解析を止めています", systemImage: "pause.circle")
                        } else if let title = viewModel.currentVideoTitle {
                            Text("解析中：\(title)")
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Text("残り \(viewModel.pendingVideoCount) 本")
                            .monospacedDigit()
                    }
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                }
            } else {
                Text(indexHint)
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
            }

            if viewModel.unreadableCount > 0 {
                Text("読み取れなかった動画：\(viewModel.unreadableCount) 本")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private var indexButton: some View {
        if viewModel.isIndexing {
            Button("止める") { viewModel.stopIndexing() }
                .buttonStyle(AppActionButtonStyle())
                .help("ここまでの索引は保存し，次は続きから解析します")
        } else {
            Button {
                viewModel.startIndexing(dataManager: dataManager, playbackCoordinator: coordinator)
            } label: {
                Label(
                    viewModel.indexedVideoCount < viewModel.targetVideoCount ? "解析を始める" : "新しい動画を確かめる",
                    systemImage: "sparkle.magnifyingglass"
                )
            }
            .buttonStyle(AppActionButtonStyle(isPrimary: viewModel.indexedVideoCount < viewModel.targetVideoCount))
            .disabled(!viewModel.isLoaded)
        }
    }

    private var indexHint: String {
        if viewModel.isLoaded, viewModel.targetVideoCount > 0, viewModel.indexedVideoCount >= viewModel.targetVideoCount {
            return "すべての動画を解析済みです．"
        }
        return "ライブラリの動画を Mac の中だけで解析し，写っているもので探せるようにします．再生中は自動で止まり，作った索引は保存して次回も使います．"
    }

    // MARK: - 結果

    @ViewBuilder
    private var resultsArea: some View {
        if viewModel.isSearching {
            ProgressView("検索中…")
        } else if let searched = viewModel.lastSearchedText {
            if viewModel.results.isEmpty {
                ContentUnavailableView {
                    Label("「\(searched)」に当たるシーンはありません", systemImage: "magnifyingglass")
                } description: {
                    Text(noResultsDescription)
                }
            } else {
                resultsList(searched: searched)
            }
        } else if viewModel.isLoaded, !viewModel.hasIndex {
            ContentUnavailableView(
                "まだ索引がありません",
                systemImage: "text.magnifyingglass",
                description: Text("「解析を始める」を押すと，動画を裏で解析します．解析の済んだ動画から順に探せます．")
            )
        } else {
            ContentUnavailableView(
                "写っているもので動画のシーンを探せます",
                systemImage: "text.magnifyingglass",
                description: Text("右上の検索欄に「海」「犬」「guitar」などと入れて Return キーを押します．結果を選ぶと，そのシーンから再生します．")
            )
        }
    }

    private var noResultsDescription: String {
        var lines: [String] = []
        if let translated = viewModel.translatedText {
            lines.append("英語に訳して探しました：\(translated)")
        }
        if !viewModel.unmatchedWords.isEmpty {
            lines.append("探せなかった語：\(viewModel.unmatchedWords.joined(separator: "，"))")
        }
        if viewModel.indexedVideoCount < viewModel.targetVideoCount {
            lines.append("まだ解析していない動画があります．")
        }
        lines.append("物・場所・景色を表す語（例：犬，砂浜，夜空，ギター）で探せます．")
        return lines.joined(separator: "\n")
    }

    private func resultsList(searched: String) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("「\(searched)」のシーン \(viewModel.results.count) 件")
                        .font(.appHeadline)
                    if let translated = viewModel.translatedText {
                        Text("英語に訳して探しました：\(translated)")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                    if !viewModel.unmatchedWords.isEmpty {
                        Text("探せなかった語：\(viewModel.unmatchedWords.joined(separator: "，"))")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.bottom, 4)

                ForEach(viewModel.results) { row in
                    resultRow(row)
                }
            }
            .padding(20)
        }
    }

    private func resultRow(_ row: SceneSearchViewModel.ResultRow) -> some View {
        Button {
            coordinator.playSingle(playlist: [row.video], current: row.video, startAt: row.startSeconds)
        } label: {
            HStack(spacing: 12) {
                MacVideoThumbnailView(videoItem: row.video, dataManager: dataManager, showsPlayGlyph: false)
                    .frame(width: thumbnailSize.width, height: thumbnailSize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 4) {
                    Text(row.video.originalFilename)
                        .font(.appBodyStrong)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Label(
                        "\(SceneSearchTimeFormatter.string(row.startSeconds)) 〜 \(SceneSearchTimeFormatter.string(row.endSeconds))",
                        systemImage: "play.fill"
                    )
                    .font(.appCaption.monospacedDigit())
                    Text(row.labels.prefix(4).map { $0.replacingOccurrences(of: "_", with: " ") }.joined(separator: " · "))
                        .font(.appMicro)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                Text("\(Int((row.score * 100).rounded()))%")
                    .font(.appCaption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .help("一致の度合い")
            }
            .padding(8)
            .contentShape(Rectangle())
            .background(NeomorphicTheme.card, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(NeomorphicTheme.cardBorder, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(row.video.originalFilename)，\(SceneSearchTimeFormatter.string(row.startSeconds)) から")
        .accessibilityHint("このシーンから再生します")
        .help("\(SceneSearchTimeFormatter.string(row.startSeconds)) から再生")
    }
}
