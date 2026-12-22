import AppKit
import AVKit
import Combine
import Foundation
import SwiftUI

// MARK: - 再生中の前後10秒をワンアクションで保存

struct StockMomentButton: View {
  let video: VideoItem
  let time: Double
  let duration: Double
  let dataManager: LibraryViewModel
  var compact = false
  @State private var notice: String?
  @State private var errorMessage: String?

  var body: some View {
    Button {
      do {
        guard let url = dataManager.fileURL(for: video) else { throw PlaybackTourError.missingFile }
        try HighlightStore.capture(url: url, time: time, duration: duration)
        // おまかせリミックス (#135) の学習に使う．保存した前後の区間を「好きな場面」として記録する．
        WatchBehaviorStore.record(WatchBehaviorEvent(
          videoID: video.id,
          startSeconds: max(0, time - HighlightStore.beforeSeconds),
          endSeconds: min(duration, time + HighlightStore.afterSeconds),
          kind: .favorited
        ))
        notice = "前後10秒を保存しました．一覧の「お楽しみ再生 → ストックした場面を再生」から見返せます．"
      } catch {
        errorMessage = "場面を保存できませんでした．\(error.localizedDescription)"
      }
    } label: {
      if compact { Image(systemName: "bookmark.badge.plus") }
      else { Label("場面を保存", systemImage: "bookmark.badge.plus") }
    }
    .keyboardShortcut("b", modifiers: [.command])
    .accessibilityLabel("場面を保存")
    .help("現在位置の前後10秒をストックします（⌘B）")
    .popover(isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
      Text(notice ?? "").font(.appBody).padding(16).frame(width: 300)
    }
    .appAlert("保存できません", isPresented: Binding(
      get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
    )) {
      Button("閉じる", role: .cancel) { errorMessage = nil }
    } message: { Text(errorMessage ?? "") }
  }
}
