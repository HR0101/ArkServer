import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// ライブラリの右クリック「由来とレシピ…」で開く，メディアの系譜（#136）とタイムライン書き出し（#137）。
///
/// - このメディアが派生メディア（MV など）なら：作り方（種別・寸法・音楽）と，元動画のどの区間をどこに使ったかを出し，
///   そのレシピを FCPXML / EDL に書き出せる。
/// - このメディアを元に作られたメディアがあれば，その一覧を出す。
struct MediaLineageSheet: View {
  let video: VideoItem
  let dataManager: LibraryViewModel

  @Environment(\.dismiss) private var dismiss
  @State private var exportMessage: String?

  private static let sheetWidth: CGFloat = 640

  private var store: MediaLineageStore { dataManager.lineageStore }
  private var record: MediaLineageRecord? { store.record(forOutputVideoID: video.id) }
  private var derived: [MediaLineageRecord] { store.derivedRecords(fromSourceVideoID: video.id) }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("由来とレシピ", systemImage: "arrow.triangle.branch")
        .font(.appTitle)
      Text(video.originalFilename)
        .font(.appBody)
        .foregroundStyle(NeomorphicTheme.muted)
        .lineLimit(1)
        .truncationMode(.middle)

      Divider()

      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          if let record {
            recipeSection(record)
          }
          if !derived.isEmpty {
            derivedSection
          }
          if record == nil, derived.isEmpty {
            Text("このメディアの由来の記録はありません．MV をライブラリへ書き出すと，元動画と区間が記録されます．")
              .font(.appBody)
              .foregroundStyle(NeomorphicTheme.muted)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(minHeight: 120, maxHeight: 420)

      if let exportMessage {
        Text(exportMessage)
          .font(.appCaption)
          .foregroundStyle(NeomorphicTheme.muted)
      }

      Divider()

      HStack(spacing: 10) {
        Button("閉じる", role: .cancel) { dismiss() }
          .keyboardShortcut(.cancelAction)
        Spacer()
        if let record {
          ForEach(TimelineExportFormat.allCases, id: \.self) { format in
            Button("\(format.displayName)を書き出す…") { export(record.recipe, as: format) }
          }
        }
      }
    }
    .padding(20)
    .frame(width: Self.sheetWidth)
    .appSheet()
  }

  // MARK: - 作り方

  @ViewBuilder
  private func recipeSection(_ record: MediaLineageRecord) -> some View {
    let recipe = record.recipe
    VStack(alignment: .leading, spacing: 8) {
      Text("作り方").font(.appHeadline)
      infoRow("種別", recipe.kind.displayName)
      infoRow("作成日時", record.createdAt.formatted(date: .abbreviated, time: .shortened))
      infoRow("画面", "\(recipe.width)×\(recipe.height)・\(Int(recipe.frameRate.rounded()))fps")
      if let music = recipe.parameters["musicTitle"] {
        infoRow("音楽", music)
      }

      Text("使った区間（\(recipe.segments.count)カット）")
        .font(.appHeadline)
        .padding(.top, 6)
      ForEach(Array(recipe.segments.enumerated()), id: \.offset) { index, segment in
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          Text("\(index + 1)")
            .font(.appCaption.monospacedDigit())
            .foregroundStyle(NeomorphicTheme.muted)
            .frame(width: 28, alignment: .trailing)
          VStack(alignment: .leading, spacing: 2) {
            Text(segment.sourceFilename)
              .font(.appBody)
              .lineLimit(1)
              .truncationMode(.middle)
              .foregroundStyle(isInLibrary(segment.sourceVideoID) ? Color.primary : NeomorphicTheme.muted)
            Text(rangeText(segment))
              .font(.appCaption.monospacedDigit())
              .foregroundStyle(NeomorphicTheme.muted)
          }
        }
      }

      let ancestors = store.ancestorVideoIDs(of: video.id)
      if ancestors.count > record.parentVideoIDs.count {
        Text("さらに元をたどると，ほかに \(ancestors.count - record.parentVideoIDs.count) 本の動画から作られています．")
          .font(.appCaption)
          .foregroundStyle(NeomorphicTheme.muted)
          .padding(.top, 4)
      }
    }
  }

  // MARK: - このメディアから作ったもの

  private var derivedSection: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("このメディアから作ったもの（\(derived.count)件）").font(.appHeadline)
      ForEach(derived) { item in
        HStack(spacing: 8) {
          Text(item.outputFilename)
            .font(.appBody)
            .lineLimit(1)
            .truncationMode(.middle)
          Spacer()
          Text(item.recipe.kind.displayName)
            .font(.appCaption)
            .foregroundStyle(NeomorphicTheme.muted)
        }
      }
    }
  }

  private func infoRow(_ label: String, _ value: String) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(label)
        .font(.appCaption)
        .foregroundStyle(NeomorphicTheme.muted)
        .frame(width: 72, alignment: .leading)
      Text(value).font(.appBody)
    }
  }

  private func rangeText(_ segment: MediaSourceSegment) -> String {
    let source = "\(Self.time(segment.sourceStartSeconds))–\(Self.time(segment.sourceStartSeconds + segment.durationSeconds))"
    let missing = isInLibrary(segment.sourceVideoID) ? "" : "（ライブラリにありません）"
    return "元動画 \(source) → 完成映像 \(Self.time(segment.timelineStartSeconds))\(missing)"
  }

  private func isInLibrary(_ videoID: UUID) -> Bool {
    dataManager.videos.contains { $0.id == videoID && !$0.isInTrash }
  }

  // MARK: - 書き出し

  /// 選んだ場所へ FCPXML / EDL を保存する。ライブラリに残っている元動画は，FCPXML にファイルの場所も書く。
  private func export(_ recipe: MediaRecipe, as format: TimelineExportFormat) {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension) ?? .plainText]
    panel.nameFieldStringValue = format.suggestedFileName(for: recipe)
    panel.canCreateDirectories = true
    panel.prompt = "書き出す"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let sources = MediaLineageSources.timelineSources(
      for: recipe,
      videos: dataManager.videos,
      fileURL: { dataManager.fileURL(for: $0) }
    )
    let text = format.export(recipe: recipe, sources: sources)
    do {
      try text.write(to: url, atomically: true, encoding: .utf8)
      exportMessage = "\(url.lastPathComponent) を書き出しました．"
    } catch {
      exportMessage = "書き出せませんでした．\(error.localizedDescription)"
    }
  }

  private static func time(_ seconds: Double) -> String {
    let safe = seconds.isFinite ? max(0, seconds) : 0
    let total = Int(safe)
    let tenths = Int((safe - Double(total)) * 10)
    return String(format: "%d:%02d.%d", total / 60, total % 60, tenths)
  }
}
