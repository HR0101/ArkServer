import Foundation
import MediaServerKit
import XCTest

@testable import ArkServer

final class DiagnosticsBundleTests: XCTestCase {
  private var workDirectory: URL!

  override func setUpWithError() throws {
    workDirectory = FileManager.default.temporaryDirectory
      .appendingPathComponent("diagnostics-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: workDirectory)
  }

  private let home = "/Users/alice"

  private func info() -> DiagnosticsInfo {
    DiagnosticsInfo(
      generatedAt: Date(timeIntervalSince1970: 1_700_000_000), appVersion: "1.0.5", appBuild: "1",
      bundleIdentifier: "hr.AllServerForMac", osVersion: "macOS 26.1", architecture: "arm64",
      physicalMemoryBytes: 16 << 30, serverEngine: "hummingbird", isServerRunning: true, isAuthEnabled: true,
      library: .ready, videoCount: 2, photoCount: 1, albumCount: 3, trashCount: 0,
      storage: [.init(name: "動画", bytes: 1 << 30)], freeDiskBytes: 40 << 30)
  }

  private func sources(access: String, update: String = "") -> DiagnosticsBundle.Sources {
    DiagnosticsBundle.Sources(info: info(), accessLogText: access, updateLogText: update, homeDirectory: home)
  }

  /// ZIP を展開して，最上位のフォルダの中身を返す．
  private func extract(_ zip: URL) throws -> URL {
    let destination = workDirectory.appendingPathComponent("extracted-\(UUID().uuidString)", isDirectory: true)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-x", "-k", zip.path, destination.path]
    try process.run()
    process.waitUntilExit()
    XCTAssertEqual(process.terminationStatus, 0, "ZIP を展開できない")
    return destination.appendingPathComponent(DiagnosticsBundle.folderName, isDirectory: true)
  }

  private func read(_ name: String, in folder: URL) throws -> String {
    try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
  }

  func testBundleHasExactlyTheThreeFilesUnderOneFolder() throws {
    let zip = workDirectory.appendingPathComponent("out.zip")
    try DiagnosticsBundle.write(sources(access: "line\n"), to: zip)
    let folder = try extract(zip)
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    XCTAssertEqual(names, ["access.log", "report.txt", "update.log"])
  }

  func testReportIsIncluded() throws {
    let zip = workDirectory.appendingPathComponent("out.zip")
    try DiagnosticsBundle.write(sources(access: ""), to: zip)
    let report = try read("report.txt", in: try extract(zip))
    XCTAssertTrue(report.contains("バージョン: 1.0.5 (1)"))
    XCTAssertTrue(report.contains("動画: 2 件"))
  }

  /// 接続元の IP・ホームのパス・PIN が，バンドルに残らない．
  func testLogsAreAnonymised() throws {
    let access = """
      2026-12-10T11:30:37.782Z 192.168.0.57 GET /thumbnail/ABC 200 12ms
      2026-12-10T11:30:38.100Z fe80::1%en0 GET /albums 401 1ms
      """ + "\n"
    let update = "置換しました: /Users/alice/Library/Application Support/x と /Users/bob/y?pin=123456\n"
    let zip = workDirectory.appendingPathComponent("out.zip")
    try DiagnosticsBundle.write(sources(access: access, update: update), to: zip)
    let folder = try extract(zip)

    let accessOut = try read("access.log", in: folder)
    XCTAssertTrue(accessOut.contains("192.168.0.x GET /thumbnail/ABC"))
    XCTAssertTrue(accessOut.contains("<ipv6> GET /albums"))
    XCTAssertFalse(accessOut.contains("192.168.0.57"))

    let updateOut = try read("update.log", in: folder)
    XCTAssertTrue(updateOut.contains("~/Library/Application Support/x"))
    XCTAssertTrue(updateOut.contains("/Users/<user>/y"))
    XCTAssertFalse(updateOut.contains("alice"))
    XCTAssertFalse(updateOut.contains("bob"))
    XCTAssertFalse(updateOut.contains("123456"))
  }

  func testMissingLogsAreStatedNotLeftEmpty() throws {
    let zip = workDirectory.appendingPathComponent("out.zip")
    try DiagnosticsBundle.write(sources(access: "", update: "  \n"), to: zip)
    let folder = try extract(zip)
    XCTAssertEqual(try read("access.log", in: folder), "(ログはありません)\n")
    XCTAssertEqual(try read("update.log", in: folder), "(ログはありません)\n")
  }

  func testOnlyTheMostRecentLinesAreKept() throws {
    let many = (1...5_000).map { "192.168.0.1 GET /x\($0) 200 1ms" }.joined(separator: "\n") + "\n"
    let zip = workDirectory.appendingPathComponent("out.zip")
    try DiagnosticsBundle.write(sources(access: many), to: zip)
    let out = try read("access.log", in: try extract(zip))
    let lines = out.split(separator: "\n")
    XCTAssertEqual(lines.count, DiagnosticsBundle.accessLogMaxLines)
    XCTAssertTrue(lines.last?.contains("/x5000") == true)
    XCTAssertFalse(out.contains("/x1 "), "古い行は残らない")
  }

  func testWritingOverAnExistingZipReplacesIt() throws {
    let zip = workDirectory.appendingPathComponent("out.zip")
    try Data("old".utf8).write(to: zip)
    try DiagnosticsBundle.write(sources(access: "x\n"), to: zip)
    XCTAssertNoThrow(try extract(zip))
  }

  func testStagingFilesAreRemovedAfterwards() throws {
    let before = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
      .filter { $0.hasPrefix("ArkServerDiagnostics-") }
    try DiagnosticsBundle.write(sources(access: "x\n"), to: workDirectory.appendingPathComponent("out.zip"))
    let after = try FileManager.default.contentsOfDirectory(atPath: FileManager.default.temporaryDirectory.path)
      .filter { $0.hasPrefix("ArkServerDiagnostics-") }
    XCTAssertEqual(after.count, before.count)
  }

  func testReadLogJoinsThePreviousGenerationBeforeTheCurrentOne() throws {
    try "old\n".write(to: workDirectory.appendingPathComponent("access.log.1"), atomically: true, encoding: .utf8)
    try "new\n".write(to: workDirectory.appendingPathComponent("access.log"), atomically: true, encoding: .utf8)
    XCTAssertEqual(DiagnosticsBundle.readLog(named: "access.log", in: workDirectory), "old\nnew\n")
    XCTAssertEqual(DiagnosticsBundle.readLog(named: "missing.log", in: workDirectory), "")
  }

  func testDirectorySizeCountsFilesRecursively() throws {
    let sub = workDirectory.appendingPathComponent("sizes/inner", isDirectory: true)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try Data(count: 100_000).write(to: sub.appendingPathComponent("a.bin"))
    try Data(count: 50_000).write(to: workDirectory.appendingPathComponent("sizes/b.bin"))
    XCTAssertGreaterThanOrEqual(DiagnosticsBundle.directorySize(at: workDirectory.appendingPathComponent("sizes")), 150_000)
    XCTAssertEqual(DiagnosticsBundle.directorySize(at: workDirectory.appendingPathComponent("nothing")), 0)
  }

  @MainActor
  func testSuggestedFileNameIsStampedAndEndsWithZip() {
    let name = DiagnosticsExporter.suggestedFileName(date: Date(timeIntervalSince1970: 1_700_000_000))
    XCTAssertTrue(name.hasPrefix("ArkServer-diagnostics-"))
    XCTAssertTrue(name.hasSuffix(".zip"))
    XCTAssertFalse(name.contains(" "))
  }
}
