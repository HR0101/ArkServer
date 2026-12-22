import Foundation
import Testing
@testable import ArkServer

/// `LockedBox.withValue`．ファイル情報のキャッシュを，複数の HTTP スレッドから足しても失われないことを確かめる．
struct LockedBoxTests {
  @Test("複数のスレッドから同時に足しても，1 件も失われない")
  func concurrentInsertionsAreNotLost() {
    let box = LockedBox<[Int: Int]>([:])
    DispatchQueue.concurrentPerform(iterations: 5_000) { index in
      box.withValue { $0[index] = index * 2 }
    }
    let result = box.value
    #expect(result.count == 5_000)
    #expect(result.allSatisfy { $0.value == $0.key * 2 })
  }

  @Test("書き換えの結果を返し，例外を投げてもロックが残らない")
  func returnsResultAndUnlocksAfterThrowing() {
    struct Failure: Error {}
    let box = LockedBox([1, 2])
    #expect(box.withValue { $0.removeLast() } == 2)
    #expect(throws: Failure.self) { try box.withValue { _ in throw Failure() } }
    #expect(box.value == [1])
  }
}
