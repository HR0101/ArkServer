#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// 2 のべき乗の長さの複素 FFT（基数 2、その場で計算）。
/// Accelerate が使える環境では `vDSP_fft_zip` を使い、非対応環境では純 Swift 実装へフォールバックする。
final class FFTPlan: @unchecked Sendable {
  let size: Int

  #if canImport(Accelerate)
  private let setup: FFTSetup
  private let log2n: vDSP_Length
  #else
  private let cosines: [Float]
  private let sines: [Float]
  private let reversed: [Int32]
  #endif

  init(size: Int) {
    precondition(size >= 2 && size & (size - 1) == 0, "FFT の長さは 2 のべき乗にする")
    self.size = size
    #if canImport(Accelerate)
    let log2n = vDSP_Length(size.trailingZeroBitCount)
    guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
      fatalError("vDSP_create_fftsetup failed for size \(size)")
    }
    self.log2n = log2n
    self.setup = setup
    #else
    var cosines = [Float](repeating: 0, count: size / 2)
    var sines = [Float](repeating: 0, count: size / 2)
    for index in 0..<size / 2 {
      let angle = -2 * Double.pi * Double(index) / Double(size)
      cosines[index] = Float(cos(angle))
      sines[index] = Float(sin(angle))
    }
    self.cosines = cosines
    self.sines = sines

    let bits = size.trailingZeroBitCount
    var reversed = [Int32](repeating: 0, count: size)
    for index in 0..<size {
      var value = index
      var result = 0
      for _ in 0..<bits {
        result = (result << 1) | (value & 1)
        value >>= 1
      }
      reversed[index] = Int32(result)
    }
    self.reversed = reversed
    #endif
  }

  #if canImport(Accelerate)
  deinit {
    vDSP_destroy_fftsetup(setup)
  }
  #endif

  /// `real`/`imag` を FFT する。`inverse` なら逆変換で、結果を長さで割って元の大きさに戻す。
  func transform(real: inout [Float], imag: inout [Float], inverse: Bool) {
    precondition(real.count == size && imag.count == size)
    #if canImport(Accelerate)
    let direction = FFTDirection(inverse ? kFFTDirection_Inverse : kFFTDirection_Forward)
    let count = vDSP_Length(size)
    let log2n = self.log2n
    let setup = self.setup
    real.withUnsafeMutableBufferPointer { re in
      imag.withUnsafeMutableBufferPointer { im in
        guard let rePtr = re.baseAddress, let imPtr = im.baseAddress else { return }
        var split = DSPSplitComplex(realp: rePtr, imagp: imPtr)
        vDSP_fft_zip(setup, &split, 1, log2n, direction)
        if inverse {
          var scale = 1.0 / Float(size)
          vDSP_vsmul(rePtr, 1, &scale, rePtr, 1, count)
          vDSP_vsmul(imPtr, 1, &scale, imPtr, 1, count)
        }
      }
    }
    #else
    real.withUnsafeMutableBufferPointer { re in
      imag.withUnsafeMutableBufferPointer { im in
        cosines.withUnsafeBufferPointer { cosines in
          sines.withUnsafeBufferPointer { sines in
            reversed.withUnsafeBufferPointer { reversed in
              Self.run(re: re, im: im, cosines: cosines, sines: sines, reversed: reversed, size: size, inverse: inverse)
            }
          }
        }
      }
    }
    #endif
  }

  #if !canImport(Accelerate)
  private static func run(
    re: UnsafeMutableBufferPointer<Float>,
    im: UnsafeMutableBufferPointer<Float>,
    cosines: UnsafeBufferPointer<Float>,
    sines: UnsafeBufferPointer<Float>,
    reversed: UnsafeBufferPointer<Int32>,
    size: Int,
    inverse: Bool
  ) {
    for index in 0..<size {
      let other = Int(reversed[index])
      if other > index {
        let r = re[index]; re[index] = re[other]; re[other] = r
        let i = im[index]; im[index] = im[other]; im[other] = i
      }
    }
    let direction: Float = inverse ? -1 : 1
    var length = 2
    while length <= size {
      let half = length / 2
      let step = size / length
      var start = 0
      while start < size {
        for offset in 0..<half {
          let wr = cosines[offset * step]
          let wi = direction * sines[offset * step]
          let upper = start + offset
          let lower = upper + half
          let tr = re[lower] * wr - im[lower] * wi
          let ti = re[lower] * wi + im[lower] * wr
          re[lower] = re[upper] - tr
          im[lower] = im[upper] - ti
          re[upper] += tr
          im[upper] += ti
        }
        start += length
      }
      length <<= 1
    }
    if inverse {
      let scale = 1 / Float(size)
      for index in 0..<size { re[index] *= scale; im[index] *= scale }
    }
  }
  #endif
}
