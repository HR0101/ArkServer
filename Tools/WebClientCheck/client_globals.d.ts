// client.js の型検査(checkJs)用の宣言。実行時には何も配信されない(#56 の段階 3)。
// client.js が window に生やしている関数を宣言する。
interface Window {
  thumbLoaded(img: HTMLImageElement): void;
  thumbFailed(img: HTMLImageElement): void;
}

// Safari 系の接頭辞つき全画面 API。
interface Document {
  webkitExitFullscreen?: () => Promise<void>;
}
