#if canImport(Accelerate)
import Accelerate
#endif
import Foundation

/// 複数チャンネルの音声。サンプルは 32bit 浮動小数点（ふつう -1...1）で、チャンネルごとに配列を持つ。
public struct AudioSignal: Equatable, Sendable {
  public var sampleRate: Double
  public var channels: [[Float]]

  /// チャンネルの長さが違うときは、いちばん短いものに合わせて切り詰める。
  public init(sampleRate: Double, channels: [[Float]]) {
    self.sampleRate = sampleRate
    let length = channels.map(\.count).min() ?? 0
    self.channels = channels.map { $0.count == length ? $0 : Array($0.prefix(length)) }
  }

  public var frameCount: Int { channels.first?.count ?? 0 }
  public var duration: Double { sampleRate > 0 ? Double(frameCount) / sampleRate : 0 }

  /// 全チャンネルの平均。解析（ピッチ・分離の判断）はこの音で行う。
  public func monoMix() -> [Float] {
    guard let first = channels.first else { return [] }
    guard channels.count > 1 else { return first }
    let count = first.count
    var mix = [Float](repeating: 0, count: count)
    guard count > 0 else { return mix }

    #if canImport(Accelerate)
    let n = vDSP_Length(count)
    for channel in channels {
      channel.withUnsafeBufferPointer { ch in
        mix.withUnsafeMutableBufferPointer { out in
          guard let chPtr = ch.baseAddress, let outPtr = out.baseAddress else { return }
          vDSP_vadd(outPtr, 1, chPtr, 1, outPtr, 1, n)
        }
      }
    }
    var scale = 1.0 / Float(channels.count)
    mix.withUnsafeMutableBufferPointer { out in
      guard let outPtr = out.baseAddress else { return }
      vDSP_vsmul(outPtr, 1, &scale, outPtr, 1, n)
    }
    #else
    for channel in channels {
      for index in 0..<count { mix[index] += channel[index] }
    }
    let scale = 1 / Float(channels.count)
    for index in 0..<count { mix[index] *= scale }
    #endif
    return mix
  }

  // MARK: - ベクトル演算ヘルパー

  static func add(_ a: [Float], _ b: [Float]) -> [Float] {
    let count = min(a.count, b.count)
    var out = [Float](repeating: 0, count: count)
    guard count > 0 else { return out }
    #if canImport(Accelerate)
    a.withUnsafeBufferPointer { aPtr in
      b.withUnsafeBufferPointer { bPtr in
        out.withUnsafeMutableBufferPointer { outPtr in
          vDSP_vadd(aPtr.baseAddress!, 1, bPtr.baseAddress!, 1, outPtr.baseAddress!, 1, vDSP_Length(count))
        }
      }
    }
    #else
    for i in 0..<count { out[i] = a[i] + b[i] }
    #endif
    return out
  }

  /// `a - b` を計算する。
  static func subtract(_ a: [Float], _ b: [Float]) -> [Float] {
    let count = min(a.count, b.count)
    var out = [Float](repeating: 0, count: count)
    guard count > 0 else { return out }
    #if canImport(Accelerate)
    // 注意: vDSP_vsub(B, 1, A, 1, C, 1, N) は A - B を計算する（第2ベクタ - 第1ベクタ）。
    b.withUnsafeBufferPointer { bPtr in
      a.withUnsafeBufferPointer { aPtr in
        out.withUnsafeMutableBufferPointer { outPtr in
          vDSP_vsub(bPtr.baseAddress!, 1, aPtr.baseAddress!, 1, outPtr.baseAddress!, 1, vDSP_Length(count))
        }
      }
    }
    #else
    for i in 0..<count { out[i] = a[i] - b[i] }
    #endif
    return out
  }

  static func scale(_ a: [Float], by factor: Float) -> [Float] {
    guard !a.isEmpty else { return [] }
    var out = [Float](repeating: 0, count: a.count)
    #if canImport(Accelerate)
    var f = factor
    a.withUnsafeBufferPointer { aPtr in
      out.withUnsafeMutableBufferPointer { outPtr in
        vDSP_vsmul(aPtr.baseAddress!, 1, &f, outPtr.baseAddress!, 1, vDSP_Length(a.count))
      }
    }
    #else
    for i in 0..<a.count { out[i] = a[i] * factor }
    #endif
    return out
  }

  static func logFloor(_ values: [Float], floor floorLevel: Float) -> [Float] {
    let count = values.count
    var out = [Float](repeating: 0, count: count)
    guard count > 0 else { return out }
    #if canImport(Accelerate)
    var offset = floorLevel
    var n = Int32(count)
    values.withUnsafeBufferPointer { vPtr in
      out.withUnsafeMutableBufferPointer { outPtr in
        vDSP_vsadd(vPtr.baseAddress!, 1, &offset, outPtr.baseAddress!, 1, vDSP_Length(count))
        vvlogf(outPtr.baseAddress!, outPtr.baseAddress!, &n)
      }
    }
    #else
    for i in 0..<count { out[i] = log(values[i] + floorLevel) }
    #endif
    return out
  }
}

/// 時間ごとの「声がありそうな度合い」（0...1）。外から与えると、声がない所を壊さずに済む。
public struct VoiceActivity: Equatable, Sendable {
  /// `values[0]` の時刻（秒）。
  public var startTime: Double
  /// 値と値の間隔（秒）。
  public var interval: Double
  public var values: [Float]

  public init(startTime: Double = 0, interval: Double, values: [Float]) {
    self.startTime = startTime
    self.interval = max(interval, .leastNonzeroMagnitude)
    self.values = values
  }

  /// `time`（秒）の値。値と値の間は直線でつなぎ、範囲の外は端の値のままにする。値が無ければ nil。
  public func value(at time: Double) -> Float? {
    guard !values.isEmpty else { return nil }
    let position = (time - startTime) / interval
    if position <= 0 { return values[0] }
    let last = values.count - 1
    if position >= Double(last) { return values[last] }
    let lower = Int(position)
    let fraction = Float(position - Double(lower))
    return values[lower] * (1 - fraction) + values[lower + 1] * fraction
  }
}
