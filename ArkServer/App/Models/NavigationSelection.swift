import Foundation

/// サイドバーで選択できる画面を表すアプリ層のModelです．
enum NavigationSelection: Hashable {
  /// 接続の画面（サーバーの開始・停止，接続先，PIN，スケジュール）。起動したときに開く。
  case home
  /// ファイルの手入れの画面（容量，重複チェック，リンクフォルダ）。
  case files
  /// 使用状況の画面（Mac の負荷，端末からのアクセス）。
  case usage
  case favorites
  /// 途中でやめた動画だけを、最後に再生した順に並べる画面。
  /// ブラウザ UI の「続きを見る」タブと同じ中身（保管庫が `/sync` で共有されているため）。
  case continueWatching
  case history
  case trash
  case sceneExtraction
  /// 曲に合わせてライブラリの動画を自動で編集する画面。
  case musicVideo
  /// 写っているものを言葉で探し，動画の該当する時刻から再生する画面（#130）。
  case sceneSearch
  /// 詳細設定のページ。設定中は左のサイドバーが項目の一覧に切り替わる。
  case settings(SettingsPane)
  /// 動画・画像のアルバムを表紙つきで一覧するページ。
  case albums
  case album(UUID)
  /// タグ・星の数などの条件で中身が決まるアルバム（#121）。定義は WebSyncStore にある。
  case smartAlbum(UUID)
  /// アルバム名の "/" 区切りで表現されるフォルダ。実体を持たないためIDではなく
  /// パス文字列で指す。動画ツリーと画像ツリーは別建てで同名フォルダが両立しうるので、
  /// どちらのツリーのフォルダかを isPhoto で区別する。
  case folder(path: String, isPhoto: Bool)
}
