import AppKit

/// ライブラリの保存先（親フォルダ）を選び，検証して保存する．設定画面と，保存先のエラー画面の両方から使う．
@MainActor
enum LibraryStorageLocationPicker {
  /// フォルダを選んで保存したら true．取り消しや，使えない場所だったときは false．
  /// 保存先は次に起動したときから使うので，終了するかを確認する．
  @discardableResult
  static func chooseAndApply() -> Bool {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "この場所を使う"
    panel.message = "ライブラリの保存先にする「親」フォルダを選んでください．その下に「\(LibraryStorageLocation.libraryFolderName)」を作ります．"
    guard panel.runModal() == .OK, let parent = panel.url else { return false }

    if let failure = LibraryStorageLocation.validate(parent: parent) {
      showFailure(failure)
      return false
    }
    LibraryStorageLocation.setCustomParent(parent)
    confirmRestart(
      path: parent.appendingPathComponent(LibraryStorageLocation.libraryFolderName).path,
      hasExistingLibrary: LibraryStorageLocation.hasExistingLibrary(in: parent)
    )
    return true
  }

  /// 選択を取り消して，標準の保存先（`~/Movies`）に戻す．
  static func resetToDefault() {
    LibraryStorageLocation.setCustomParent(nil)
    confirmRestart(path: nil, hasExistingLibrary: false)
  }

  private static func showFailure(_ failure: LibraryStorageLocation.ValidationFailure) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "この場所は保存先にできません"
    alert.informativeText = failure.message
    alert.addButton(withTitle: "OK")
    alert.runModal()
  }

  /// 次の起動から変わることと，いまのライブラリには何もしないことを伝え，終了するかを尋ねる．
  private static func confirmRestart(path: String?, hasExistingLibrary: Bool) {
    let alert = NSAlert()
    alert.alertStyle = .informational
    if let path {
      alert.messageText = "保存先を変更しました"
      let existing = hasExistingLibrary
        ? "この場所には既存のライブラリがあります．次回の起動で，それを開きます．"
        : "この場所には，まだライブラリがありません．次回の起動では，空のライブラリで始まります．"
      alert.informativeText = "次回の起動から，\(path) を使います．\n\(existing)\n"
        + "いまのライブラリは，移動も削除もされず，元の場所に残ります．"
    } else {
      alert.messageText = "標準の保存先に戻しました"
      alert.informativeText = "次回の起動から，標準の保存先（~/Movies/\(LibraryStorageLocation.libraryFolderName)）を使います．"
        + "いまのライブラリは，移動も削除もされません．"
    }
    alert.addButton(withTitle: "今すぐ終了")
    alert.addButton(withTitle: "あとで")
    if alert.runModal() == .alertFirstButtonReturn {
      NSApplication.shared.terminate(nil)
    }
  }
}
