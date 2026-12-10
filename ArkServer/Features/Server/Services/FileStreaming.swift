import Foundation

/// ファイルを，固定の小さなバッファで少しずつ読みながら送り出す(動画の配信用)。
///
/// 大きな動画を何本も同時に配信しても，接続ごとのメモリが一定で済むようにする。
/// 以前は 2 MiB のバッファに読んだあと，送るたびに Data へ同じ大きさのコピーを作っていたので，
/// 接続ごとに数 MiB を使っていた。ここでは，バッファの中身を，コピーせずにそのまま送り先へ渡す。
enum FileStreaming {
  /// 1 回に読んで送る大きさ。接続ごとに確保するバッファの大きさでもある。
  static let defaultChunkBytes = 256 * 1024

  /// `path` の `start` から `length` バイトを，`chunkBytes` ずつ読み，そのたびに `write` へ渡す。
  ///
  /// `write` に渡すバッファは，その呼び出しの間だけ有効(次の読み込みで上書きされる)。
  /// 送り終わるまでに戻る同期的な書き込みだけを想定している。
  /// 開けない・読めない・書き込みに失敗したときは，そこで止める。
  /// - Returns: 送れたバイト数
  @discardableResult
  static func stream(
    path: String,
    start: UInt64,
    length: UInt64,
    chunkBytes: Int = defaultChunkBytes,
    write: (UnsafeRawBufferPointer) throws -> Void
  ) -> UInt64 {
    guard length > 0, chunkBytes > 0 else { return 0 }
    let fileDescriptor = open(path, O_RDONLY)
    guard fileDescriptor != -1 else { return 0 }
    defer { close(fileDescriptor) }

    let buffer = UnsafeMutableRawPointer.allocate(byteCount: chunkBytes, alignment: 16)
    defer { buffer.deallocate() }

    var offset = start
    var remaining = length
    var sent: UInt64 = 0
    while remaining > 0 {
      let wanted = Int(min(UInt64(chunkBytes), remaining))
      let bytesRead = pread(fileDescriptor, buffer, wanted, off_t(offset))
      if bytesRead < 0 {
        if errno == EINTR { continue }
        break
      }
      // 途中でファイルが短くなったときは，読めた分だけで止める
      if bytesRead == 0 { break }
      do {
        try write(UnsafeRawBufferPointer(start: buffer, count: bytesRead))
      } catch {
        break
      }
      offset += UInt64(bytesRead)
      remaining -= UInt64(bytesRead)
      sent += UInt64(bytesRead)
    }
    return sent
  }
}
