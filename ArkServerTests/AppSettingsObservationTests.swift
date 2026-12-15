import Foundation
import Observation
import Testing
@testable import ArkServer

/// アプリ全体の設定（#109: @Observable）．
/// 保存（didSet）が変わらないこと，画面が読んだ設定の変更だけが通知されることを確かめる．
/// 以前は，設定のどれかが変わると，設定を持つ画面（サムネイル 1 枚ずつまで）がすべて描き直されていた．
@MainActor
@Suite(.serialized)
struct AppSettingsObservationTests {
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  private static let keys = [
    "library.thumbnailOption", "library.customThumbnailTime", "library.sortOrder", "library.sortReversed",
    "library.columnCount", "library.showTitles", "library.showImportDates",
    NeomorphicTheme.darkBaseDefaultsKey, "sidebar.showsAlbumDetails",
  ]

  /// 実際の UserDefaults を使うので，触ったキーを元に戻す。
  private func withRestoredDefaults(_ body: () throws -> Void) rethrows {
    let saved = Self.keys.map { UserDefaults.standard.object(forKey: $0) }
    defer {
      for (key, value) in zip(Self.keys, saved) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
      }
    }
    try body()
  }

  private func track(_ read: @escaping () -> Void) -> ChangeFlag {
    let flag = ChangeFlag()
    withObservationTracking(read) { flag.markChanged() }
    return flag
  }

  @Test("変えた設定は保存され，次に作ったときに読み戻される（didSet が働く）")
  func changesArePersisted() {
    withRestoredDefaults {
      let settings = AppSettings()
      settings.columnCount = 7
      settings.showTitles = false
      settings.sortReversed = true
      settings.neomorphicDarkBase = false
      settings.sidebarShowsAlbumDetails = false

      let reloaded = AppSettings()
      #expect(reloaded.columnCount == 7)
      #expect(reloaded.showTitles == false)
      #expect(reloaded.sortReversed == true)
      #expect(reloaded.neomorphicDarkBase == false)
      #expect(reloaded.sidebarShowsAlbumDetails == false)
      #expect(NeomorphicTheme.isDarkBase == false, "外観の色は，同じキーを直接読む")
    }
  }

  @Test("外観を読んでいる画面（ルートの preferredColorScheme）には，外観の切り替えが通知される")
  func darkBaseChangeNotifiesTheRoot() {
    withRestoredDefaults {
      let settings = AppSettings()
      let root = track { _ = settings.neomorphicDarkBase }
      settings.neomorphicDarkBase.toggle()
      #expect(root.isChanged)
    }
  }

  @Test("一覧の列数を読んでいる画面には通知され，サムネイルの設定だけを読む画面には通知されない")
  func onlyReadSettingsNotify() {
    withRestoredDefaults {
      let settings = AppSettings()
      let grid = track { _ = settings.columnCount }
      // サムネイル 1 枚ずつが読むのは，サムネイルの取り方だけ。
      let thumbnail = track {
        _ = settings.thumbnailOption
        _ = settings.customThumbnailTime
      }

      settings.columnCount += 1

      #expect(grid.isChanged)
      #expect(!thumbnail.isChanged, "列数を動かしても，サムネイルは描き直さない")
    }
  }
}
