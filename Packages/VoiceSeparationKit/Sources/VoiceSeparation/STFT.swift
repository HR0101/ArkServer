#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// 短時間フーリエ変換の結果。`frames` 個の時間枠それぞれに、0 Hz からナイキスト周波数までの `bins` 個の複素数を持つ。
struct Spectrogram {
  let frames: Int
  let bins: Int
  var real: [Float]
  var imag: [Float]

  init(frames: Int, bins: Int) {
    self.frames = frames
    self.bins = bins
    real = [Float](repeating: 0, count: frames * bins)
    imag = [Float](repeating: 0, count: frames * bins)
  }

  /// 振幅（複素数の絶対値）。
  func magnitudes() -> [Float] {
    let count = real.count
    var result = [Float](repeating: 0, count: count)
    guard count > 0 else { return result }
    #if canImport(Accelerate)
    real.withUnsafeBufferPointer { re in
      imag.withUnsafeBufferPointer { im in
        result.withUnsafeMutableBufferPointer { out in
          guard let rePtr = re.baseAddress, let imPtr = im.baseAddress, let outPtr = out.baseAddress else { return }
          var split = DSPSplitComplex(
            realp: UnsafeMutablePointer(mutating: rePtr),
            imagp: UnsafeMutablePointer(mutating: imPtr)
          )
          vDSP_zvmags(&split, 1, outPtr, 1, vDSP_Length(count))
          var n = Int32(count)
          vvsqrtf(outPtr, outPtr, &n)
        }
      }
    }
    #else
    for index in 0..<count {
      result[index] = (real[index] * real[index] + imag[index] * imag[index]).squareRoot()
    }
    #endif
    return result
  }

  /// 実部・虚部の両方に時間×周波数のゲインを掛ける。
  mutating func applyGains(_ gains: [Float]) {
    precondition(gains.count == real.count)
    guard !real.isEmpty else { return }
    #if canImport(Accelerate)
    let count = vDSP_Length(real.count)
    gains.withUnsafeBufferPointer { g in
      guard let gPtr = g.baseAddress else { return }
      real.withUnsafeMutableBufferPointer { re in
        guard let rePtr = re.baseAddress else { return }
        vDSP_vmul(rePtr, 1, gPtr, 1, rePtr, 1, count)
      }
      imag.withUnsafeMutableBufferPointer { im in
        guard let imPtr = im.baseAddress else { return }
        vDSP_vmul(imPtr, 1, gPtr, 1, imPtr, 1, count)
      }
    }
    #else
    for position in 0..<real.count {
      real[position] *= gains[position]
      imag[position] *= gains[position]
    }
    #endif
  }
}

/// 窓をずらしながら FFT し、逆変換で元の波形に戻せる（ハン窓、重ね合わせ加算）。
///
/// 時間枠 `t` の中心は `t * hop` サンプル目。先頭と末尾も窓に覆われるよう、前後に半枠ぶんはみ出して並べる。
final class STFT {
  let fftSize: Int
  let hop: Int
  let bins: Int
  private let plan: FFTPlan
  private let window: [Float]
  private let windowSquared: [Float]

  init(fftSize: Int, hop: Int) {
    precondition(hop > 0 && hop <= fftSize / 2, "hop は窓の半分以下にする")
    self.fftSize = fftSize
    self.hop = hop
    bins = fftSize / 2 + 1
    plan = FFTPlan(size: fftSize)
    let win = (0..<fftSize).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(fftSize))) }
    window = win
    #if canImport(Accelerate)
    var sq = [Float](repeating: 0, count: fftSize)
    win.withUnsafeBufferPointer { w in
      sq.withUnsafeMutableBufferPointer { out in
        guard let wPtr = w.baseAddress, let outPtr = out.baseAddress else { return }
        vDSP_vsq(wPtr, 1, outPtr, 1, vDSP_Length(fftSize))
      }
    }
    windowSquared = sq
    #else
    windowSquared = win.map { $0 * $0 }
    #endif
  }

  func frameCount(forLength length: Int) -> Int {
    length <= 0 ? 0 : (length + hop - 1) / hop + 1
  }

  /// 時間枠 `frame` の中心の時刻（秒）。
  func centerTime(ofFrame frame: Int, sampleRate: Double) -> Double {
    Double(frame * hop) / sampleRate
  }

  func analyze(_ samples: [Float]) -> Spectrogram {
    let frames = frameCount(forLength: samples.count)
    var spectrogram = Spectrogram(frames: frames, bins: bins)
    guard frames > 0 else { return spectrogram }

    var real = [Float](repeating: 0, count: fftSize)
    var imag = [Float](repeating: 0, count: fftSize)
    let halfFFT = fftSize / 2

    for frame in 0..<frames {
      let start = frame * hop - halfFFT
      #if canImport(Accelerate)
      real.withUnsafeMutableBufferPointer { re in
        imag.withUnsafeMutableBufferPointer { im in
          guard let rePtr = re.baseAddress, let imPtr = im.baseAddress else { return }
          vDSP_vclr(rePtr, 1, vDSP_Length(fftSize))
          vDSP_vclr(imPtr, 1, vDSP_Length(fftSize))
          let firstLocal = max(0, -start)
          let lastLocal = min(fftSize, samples.count - start)
          if lastLocal > firstLocal {
            let count = vDSP_Length(lastLocal - firstLocal)
            samples.withUnsafeBufferPointer { src in
              window.withUnsafeBufferPointer { win in
                guard let srcPtr = src.baseAddress, let winPtr = win.baseAddress else { return }
                vDSP_vmul(srcPtr + (start + firstLocal), 1, winPtr + firstLocal, 1, rePtr + firstLocal, 1, count)
              }
            }
          }
        }
      }
      #else
      for index in 0..<fftSize {
        let source = start + index
        real[index] = (source >= 0 && source < samples.count) ? samples[source] * window[index] : 0
        imag[index] = 0
      }
      #endif

      plan.transform(real: &real, imag: &imag, inverse: false)
      let base = frame * bins
      spectrogram.real.replaceSubrange(base..<(base + bins), with: real[0..<bins])
      spectrogram.imag.replaceSubrange(base..<(base + bins), with: imag[0..<bins])
    }
    return spectrogram
  }

  func synthesize(_ spectrogram: Spectrogram, length: Int) -> [Float] {
    var output = [Float](repeating: 0, count: length)
    guard length > 0, spectrogram.frames > 0 else { return output }

    var weight = [Float](repeating: 0, count: length)
    var real = [Float](repeating: 0, count: fftSize)
    var imag = [Float](repeating: 0, count: fftSize)
    let halfFFT = fftSize / 2

    for frame in 0..<spectrogram.frames {
      let base = frame * bins
      real.replaceSubrange(0..<bins, with: spectrogram.real[base..<(base + bins)])
      imag.replaceSubrange(0..<bins, with: spectrogram.imag[base..<(base + bins)])

      // 実数の波形に戻るよう、負の周波数側は共役にする。
      imag[0] = 0
      imag[bins - 1] = 0
      for bin in 1..<(bins - 1) {
        real[fftSize - bin] = real[bin]
        imag[fftSize - bin] = -imag[bin]
      }
      plan.transform(real: &real, imag: &imag, inverse: true)

      let start = frame * hop - halfFFT
      #if canImport(Accelerate)
      let firstLocal = max(0, -start)
      let lastLocal = min(fftSize, length - start)
      if lastLocal > firstLocal {
        let count = vDSP_Length(lastLocal - firstLocal)
        let targetOffset = start + firstLocal
        real.withUnsafeBufferPointer { re in
          window.withUnsafeBufferPointer { win in
            windowSquared.withUnsafeBufferPointer { wSq in
              output.withUnsafeMutableBufferPointer { out in
                weight.withUnsafeMutableBufferPointer { w in
                  guard let rePtr = re.baseAddress,
                        let winPtr = win.baseAddress,
                        let wSqPtr = wSq.baseAddress,
                        let outPtr = out.baseAddress,
                        let wPtr = w.baseAddress else { return }
                  // out[target..] = re[local..] * win[local..] + out[target..]
                  vDSP_vma(
                    rePtr + firstLocal, 1,
                    winPtr + firstLocal, 1,
                    outPtr + targetOffset, 1,
                    outPtr + targetOffset, 1,
                    count
                  )
                  vDSP_vadd(wPtr + targetOffset, 1, wSqPtr + firstLocal, 1, wPtr + targetOffset, 1, count)
                }
              }
            }
          }
        }
      }
      #else
      for index in 0..<fftSize {
        let target = start + index
        guard target >= 0 && target < length else { continue }
        output[target] += real[index] * window[index]
        weight[target] += windowSquared[index]
      }
      #endif
    }

    #if canImport(Accelerate)
    var minWeight: Float = 1e-3
    var maxWeight = Float.greatestFiniteMagnitude
    let n = vDSP_Length(length)
    weight.withUnsafeMutableBufferPointer { w in
      output.withUnsafeMutableBufferPointer { out in
        guard let wPtr = w.baseAddress, let outPtr = out.baseAddress else { return }
        vDSP_vclip(wPtr, 1, &minWeight, &maxWeight, wPtr, 1, n)
        // vDSP_vdiv(B, 1, A, 1, C, 1, N) -> C = A / B
        vDSP_vdiv(wPtr, 1, outPtr, 1, outPtr, 1, n)
      }
    }
    #else
    for index in 0..<length { output[index] /= max(weight[index], 1e-3) }
    #endif
    return output
  }
}
