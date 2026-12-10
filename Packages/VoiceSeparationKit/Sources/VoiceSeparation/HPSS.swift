#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// Harmonic-Percussive Source Separation（2次元メディアンフィルタ + Wiener ソフトマスク）。
///
/// 時間方向のメディアンフィルタで「持続する調和音成分 $H$」を、周波数方向のメディアンフィルタで
/// 「広帯域かつ突発的な打撃・効果音成分 $P$」を抽出し、$H^p / (H^p + P^p + \epsilon)$ でマスクを作る。
struct HPSS: Sendable {
  /// 時間×周波数の振幅スペクトログラム（row-major: `frames * bins`）から調和音マスク（0...1）を返す。
  /// `evaluatedBins` を指定すると先頭 `evaluatedBins` ビンのみを対象にマスクを返す（`min(bins, evaluatedBins + freqHalfWindow)` まで参照して境界精度を保つ）。
  static func harmonicMask(
    magnitude: [Float],
    frames: Int,
    bins: Int,
    evaluatedBins: Int? = nil,
    timeHalfWindow: Int,
    freqHalfWindow: Int,
    timeStride: Int = 1,
    power: Float = 2.0
  ) -> [Float] {
    let targetBins = min(bins, evaluatedBins ?? bins)
    let count = frames * targetBins
    guard frames > 0, bins > 0, targetBins > 0, magnitude.count == frames * bins else {
      return [Float](repeating: 0, count: max(0, count))
    }

    let safeTimeStride = max(1, timeStride)
    var harmonic = [Float](repeating: 0, count: count)
    var percussive = [Float](repeating: 0, count: count)

    // 1. 時間方向のメディアン（列単位でコピーしてシーケンシャルアクセスにする）
    var column = [Float](repeating: 0, count: frames)
    let timeWindowCap = max(1, (2 * timeHalfWindow) / safeTimeStride + 2)
    var scratch = [Float](repeating: 0, count: max(timeWindowCap, 2 * freqHalfWindow + 2))

    magnitude.withUnsafeBufferPointer { mag in
      guard let magPtr = mag.baseAddress else { return }
      harmonic.withUnsafeMutableBufferPointer { harm in
        guard let harmPtr = harm.baseAddress else { return }
        column.withUnsafeMutableBufferPointer { col in
          guard let colPtr = col.baseAddress else { return }
          scratch.withUnsafeMutableBufferPointer { buf in
            guard let bufPtr = buf.baseAddress else { return }
            for bin in 0..<targetBins {
              for frame in 0..<frames {
                colPtr[frame] = magPtr[frame * bins + bin]
              }
              for frame in 0..<frames {
                let lo = max(0, frame - timeHalfWindow)
                let hi = min(frames - 1, frame + timeHalfWindow)
                var n = 0
                var t = lo
                while t <= hi {
                  bufPtr[n] = colPtr[t]
                  n += 1
                  t += safeTimeStride
                }
                harmPtr[frame * targetBins + bin] = median(bufPtr, count: n)
              }
            }
          }
        }
      }

      // 2. 周波数方向のメディアン（行単位で連続メモリを読む。境界参照はフル bins まで許可）
      percussive.withUnsafeMutableBufferPointer { perc in
        guard let percPtr = perc.baseAddress else { return }
        scratch.withUnsafeMutableBufferPointer { buf in
          guard let bufPtr = buf.baseAddress else { return }
          for frame in 0..<frames {
            let srcRow = magPtr + (frame * bins)
            let dstRow = percPtr + (frame * targetBins)
            for bin in 0..<targetBins {
              let lo = max(0, bin - freqHalfWindow)
              let hi = min(bins - 1, bin + freqHalfWindow)
              let n = hi - lo + 1
              bufPtr.update(from: srcRow + lo, count: n)
              dstRow[bin] = median(bufPtr, count: n)
            }
          }
        }
      }
    }

    // 3. ソフトマスク H^p / (H^p + P^p + eps)
    var mask = [Float](repeating: 0, count: count)
    let eps: Float = 1e-12
    #if canImport(Accelerate)
    if power == 2.0 {
      var h2 = [Float](repeating: 0, count: count)
      var p2 = [Float](repeating: 0, count: count)
      let n = vDSP_Length(count)
      var epsScalar = eps
      harmonic.withUnsafeBufferPointer { hPtr in
        percussive.withUnsafeBufferPointer { pPtr in
          h2.withUnsafeMutableBufferPointer { h2Ptr in
            p2.withUnsafeMutableBufferPointer { p2Ptr in
              mask.withUnsafeMutableBufferPointer { mPtr in
                vDSP_vsq(hPtr.baseAddress!, 1, h2Ptr.baseAddress!, 1, n)
                vDSP_vsq(pPtr.baseAddress!, 1, p2Ptr.baseAddress!, 1, n)
                vDSP_vadd(h2Ptr.baseAddress!, 1, p2Ptr.baseAddress!, 1, p2Ptr.baseAddress!, 1, n)
                vDSP_vsadd(p2Ptr.baseAddress!, 1, &epsScalar, p2Ptr.baseAddress!, 1, n)
                vDSP_vdiv(p2Ptr.baseAddress!, 1, h2Ptr.baseAddress!, 1, mPtr.baseAddress!, 1, n)
              }
            }
          }
        }
      }
      return mask
    }
    #endif

    for i in 0..<count {
      let hp = power == 2.0 ? harmonic[i] * harmonic[i] : pow(harmonic[i], power)
      let pp = power == 2.0 ? percussive[i] * percussive[i] : pow(percussive[i], power)
      mask[i] = hp / (hp + pp + eps)
    }
    return mask
  }

  /// アロケーションなしのインプレース中央値（挿入ソート + Quickselect）。
  private static func median(_ ptr: UnsafeMutablePointer<Float>, count: Int) -> Float {
    guard count > 0 else { return 0 }
    if count == 1 { return ptr[0] }
    if count == 2 { return 0.5 * (ptr[0] + ptr[1]) }

    // 極小要素数のみ挿入ソート、それ以外は Quickselect で部分選択する。
    if count <= 9 {
      for i in 1..<count {
        let key = ptr[i]
        var j = i - 1
        while j >= 0 && ptr[j] > key {
          ptr[j + 1] = ptr[j]
          j -= 1
        }
        ptr[j + 1] = key
      }
      return ptr[count / 2]
    }

    // 要素数が多いときは反復 Quickselect で O(N) 平均。
    let target = count / 2
    var lo = 0
    var hi = count - 1
    while lo < hi {
      let mid = (lo + hi) >> 1
      let pivot = ptr[mid]
      var i = lo
      var j = hi
      while i <= j {
        while ptr[i] < pivot { i += 1 }
        while ptr[j] > pivot { j -= 1 }
        if i <= j {
          let tmp = ptr[i]
          ptr[i] = ptr[j]
          ptr[j] = tmp
          i += 1
          j -= 1
        }
      }
      if target <= j {
        hi = j
      } else if target >= i {
        lo = i
      } else {
        break
      }
    }
    return ptr[target]
  }
}
