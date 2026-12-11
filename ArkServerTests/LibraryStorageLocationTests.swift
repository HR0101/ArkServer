import Foundation
import Testing
@testable import ArkServer

/// ライブラリの保存先を選べる機能（#174）の，設定・検証・優先順位．
struct LibraryStorageLocationTests {
  // MARK: - 補助

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("LibraryStorageLocationTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  /// 実際の設定に触れない，使い捨ての UserDefaults．
  private func makeDefaults() -> (UserDefaults, String) {
    let name = "LibraryStorageLocationTests-\(UUID().uuidString)"
    return (UserDefaults(suiteName: name)!, name)
  }

  // MARK: - 設定の保存

  @Test func customParentIsNilUntilSet() {
    let (defaults, name) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: name) }
    #expect(LibraryStorageLocation.customParent(defaults: defaults) == nil)
  }

  @Test func setAndClearCustomParent() {
    let (defaults, name) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: name) }
    let parent = URL(fileURLWithPath: "/Volumes/External", isDirectory: true)

    LibraryStorageLocation.setCustomParent(parent, defaults: defaults)
    #expect(LibraryStorageLocation.customParent(defaults: defaults)?.path == "/Volumes/External")

    LibraryStorageLocation.setCustomParent(nil, defaults: defaults)
    #expect(LibraryStorageLocation.customParent(defaults: defaults) == nil)
  }

  @Test func emptyStoredPathIsTreatedAsUnset() {
    let (defaults, name) = makeDefaults()
    defer { defaults.removePersistentDomain(forName: name) }
    defaults.set("", forKey: LibraryStorageLocation.userDefaultsKey)
    #expect(LibraryStorageLocation.customParent(defaults: defaults) == nil)
  }

  // MARK: - 優先順位

  @Test func testOverrideWinsOverCustomAndDefault() {
    let result = LibraryStorageLocation.resolveMoviesDirectory(
      testOverride: URL(fileURLWithPath: "/tmp/test/Movies"),
      customParent: URL(fileURLWithPath: "/Volumes/External"),
      systemDefault: URL(fileURLWithPath: "/Users/me/Movies")
    )
    #expect(result?.path == "/tmp/test/Movies")
  }

  @Test func customWinsOverDefault() {
    let result = LibraryStorageLocation.resolveMoviesDirectory(
      testOverride: nil,
      customParent: URL(fileURLWithPath: "/Volumes/External"),
      systemDefault: URL(fileURLWithPath: "/Users/me/Movies")
    )
    #expect(result?.path == "/Volumes/External")
  }

  @Test func fallsBackToSystemDefault() {
    let result = LibraryStorageLocation.resolveMoviesDirectory(
      testOverride: nil,
      customParent: nil,
      systemDefault: URL(fileURLWithPath: "/Users/me/Movies")
    )
    #expect(result?.path == "/Users/me/Movies")
  }

  @Test func staysNilWhenNothingIsAvailable() {
    #expect(LibraryStorageLocation.resolveMoviesDirectory(testOverride: nil, customParent: nil, systemDefault: nil) == nil)
  }

  // MARK: - 親フォルダの検証

  @Test func validFolderPasses() throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    #expect(LibraryStorageLocation.validate(parent: parent) == nil)
  }

  @Test func missingFolderIsRejected() {
    let missing = FileManager.default.temporaryDirectory
      .appendingPathComponent("LibraryStorageLocationTests-missing-\(UUID().uuidString)")
    #expect(LibraryStorageLocation.validate(parent: missing) == .notFound)
  }

  @Test func plainFileIsRejected() throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    let file = parent.appendingPathComponent("not-a-folder.txt")
    try Data("x".utf8).write(to: file)
    #expect(LibraryStorageLocation.validate(parent: file) == .notDirectory)
  }

  @Test func readOnlyFolderIsRejected() throws {
    let parent = try makeDirectory()
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path)
      try? FileManager.default.removeItem(at: parent)
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: parent.path)
    #expect(LibraryStorageLocation.validate(parent: parent) == .notWritable)
  }

  @Test func pickingTheLibraryFolderItselfIsRejected() throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    let itself = parent.appendingPathComponent(LibraryStorageLocation.libraryFolderName, isDirectory: true)
    try FileManager.default.createDirectory(at: itself, withIntermediateDirectories: true)
    #expect(LibraryStorageLocation.validate(parent: itself) == .isLibraryFolderItself)
  }

  @Test func everyFailureHasAMessage() {
    let failures: [LibraryStorageLocation.ValidationFailure] = [.notFound, .notDirectory, .notWritable, .isLibraryFolderItself]
    for failure in failures { #expect(!failure.message.isEmpty) }
  }

  // MARK: - 既存ライブラリの検出

  @Test func detectsAnExistingLibrary() throws {
    let parent = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: parent) }
    #expect(!LibraryStorageLocation.hasExistingLibrary(in: parent))

    let root = parent.appendingPathComponent(LibraryStorageLocation.libraryFolderName, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    #expect(!LibraryStorageLocation.hasExistingLibrary(in: parent), "フォルダだけで library.json が無ければ，既存のライブラリとは見なさない")

    try Data("{}".utf8).write(to: root.appendingPathComponent(LibraryStorageLocation.libraryFileName))
    #expect(LibraryStorageLocation.hasExistingLibrary(in: parent))
  }

  // MARK: - 起動時の保存先（LibraryViewModel）

  /// 選んだ親フォルダの下に `MacVideoServerData` が作られ，標準の場所には何も作られないこと．
  @Test @MainActor func libraryViewModelUsesTheResolvedParent() throws {
    let parent = try makeDirectory()
    let unusedDefault = try makeDirectory()
    defer {
      try? FileManager.default.removeItem(at: parent)
      try? FileManager.default.removeItem(at: unusedDefault)
    }
    let environment = LibraryStorageEnvironment(
      moviesDirectory: {
        LibraryStorageLocation.resolveMoviesDirectory(testOverride: nil, customParent: parent, systemDefault: unusedDefault)
      },
      downloadsDirectory: { parent.appendingPathComponent("Downloads") },
      createDirectory: { url in try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    )
    let viewModel = LibraryViewModel(storageEnvironment: environment)

    #expect(viewModel.appRootURL.path == parent.appendingPathComponent(LibraryStorageLocation.libraryFolderName).path)
    #expect(FileManager.default.fileExists(atPath: viewModel.appRootURL.path))
    #expect(!FileManager.default.fileExists(atPath: unusedDefault.appendingPathComponent(LibraryStorageLocation.libraryFolderName).path),
            "標準の場所には何も作らない")
  }
}
