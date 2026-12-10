import CryptoKit
import Foundation
import Testing
@testable import ArkServer

@Suite(.serialized)
@MainActor
struct AppUpdaterTests {
    @Test func semanticVersions() throws {
        let ordered = ["1.0.0-alpha", "1.0.0-alpha.1", "1.0.0-alpha.beta", "1.0.0-beta", "1.0.0-beta.2", "1.0.0-beta.11", "1.0.0-rc.1", "1.0.0", "1.0.1", "1.2", "1.10"]
        let versions = try ordered.map { try #require(UpdateVersion($0)) }
        for (a, b) in zip(versions, versions.dropFirst()) { #expect(a < b) }
        #expect(UpdateVersion("v1.2.0") == UpdateVersion("1.2"))
        #expect(UpdateVersion("1.0.0+build.2") == UpdateVersion("1.0.0+build.1"))
        for invalid in ["", "1..2", "1.2.3.4", "1.0.0-", "01.2.3", "1.0.0-01", "1.0.0+", "garbage"] {
            #expect(UpdateVersion(invalid) == nil)
        }
        let current = try #require(UpdateVersion("1.0.0"))
        #expect(try #require(UpdateVersion("1.0.0+2")).isNewer(than: current, currentBuild: 1))
        #expect(!current.isNewer(than: current, currentBuild: 1))
        #expect(!(try #require(UpdateVersion("0.9.0+99"))).isNewer(than: current, currentBuild: 1))
    }

    @Test func checksAndSkipPersistence() async throws {
        let (updater, defaults, session, suite) = try fixture()
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }
        UpdateMockProtocol.response = (200, releaseJSON(), nil)
        // Automatic detection stops at availability; installation requires user action.
        updater.check(manual: false)
        #expect(updater.state == .checking)
        await finish(updater)
        guard case .available(let release) = updater.state else { Issue.record("Expected update"); return }
        #expect(release.downloadURL != nil)
        #expect(updater.lastCheck != nil)
        updater.skip(release)
        #expect(updater.state == .idle)
        updater.check(manual: false)
        await finish(updater)
        #expect(updater.state == .idle)
        updater.check(manual: true)
        await finish(updater)
        #expect(updater.state == .available(release))
        updater.automaticallyChecks = false
        let restored = AppUpdater(defaults: defaults, session: session, version: "1.0", build: "1", presentsWindows: false)
        #expect(!restored.automaticallyChecks)
        #expect(restored.lastCheck != nil)
        UpdateMockProtocol.response = (200, releaseJSON(tag: "v3.0.0"), nil)
        updater.check(manual: false)
        await finish(updater)
        guard case .available(let newer) = updater.state else { Issue.record("New version should not be skipped"); return }
        #expect(newer.tag_name == "v3.0.0")
    }

    @Test func sameAndOlderAreUpToDate() async throws {
        let (updater, defaults, session, suite) = try fixture()
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }
        for tag in ["v1.0.0", "v0.9.0"] {
            UpdateMockProtocol.response = (200, releaseJSON(tag: tag), nil)
            updater.check(manual: true)
            await finish(updater)
            #expect(updater.state == .upToDate)
        }
        UpdateMockProtocol.response = (404, Data(), nil)
        updater.check(manual: true)
        await finish(updater)
        #expect(updater.state == .noRelease)
    }

    @Test func malformedAndNetworkErrors() async throws {
        let (updater, defaults, session, suite) = try fixture()
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }
        for response: (Int, Data, Error?) in [
            (200, Data("not JSON".utf8), nil),
            (200, releaseJSON(tag: "nonsense"), nil),
            (403, Data(), nil), (429, Data(), nil), (500, Data(), nil),
            (200, Data(), URLError(.notConnectedToInternet)),
            (200, Data(), URLError(.timedOut))
        ] {
            UpdateMockProtocol.response = response
            updater.check(manual: true)
            await finish(updater)
            guard case .failed = updater.state else { Issue.record("Expected visible manual error"); continue }
            #expect(updater.lastCheck == nil)
            updater.check(manual: false)
            await finish(updater)
            #expect(updater.state == .idle)
        }
    }

    @Test func downloadCancellationRestoresOffer() async throws {
        let (updater, defaults, session, suite) = try fixture()
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }
        let release = try JSONDecoder().decode(AppRelease.self, from: releaseJSON())
        updater.download(release)
        #expect(updater.state == .downloading(release))
        updater.check(manual: true)
        #expect(updater.state == .downloading(release))
        updater.cancelDownload()
        #expect(updater.state == .available(release))
        try await Task.sleep(for: .milliseconds(50))
        #expect(updater.state == .available(release))
        #expect(updater.progress == nil)
    }

    @Test func onlyRepositoryAssetsAreTrusted() throws {
        #expect(!AppRelease.trustedURL(URL(string: "http://github.com/HR0101/ArkServer/releases/tag/v2")!))
        #expect(!AppRelease.trustedURL(URL(string: "https://evil.example/HR0101/ArkServer/releases/tag/v2")!))
        #expect(!AppRelease.trustedURL(URL(string: "https://github.com/HR0101/Other/releases/tag/v2")!))
        #expect(AppRelease.trustedURL(URL(string: "https://github.com/HR0101/ArkServer/releases/download/v2/ArkServer.dmg")!, download: true))
    }

    @Test func downloadReportsProgressAndSavesDMG() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UpdaterDownloadTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let (updater, defaults, session, suite) = try fixture(downloadsDirectory: directory)
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }

        let payload = Data(repeating: 0x5A, count: 64 * 1024)
        UpdateMockProtocol.response = (200, payload, nil)
        UpdateMockProtocol.chunkDelay = 0.03
        defer { UpdateMockProtocol.chunkDelay = 0 }

        let release = try JSONDecoder().decode(AppRelease.self, from: releaseJSON())
        updater.download(release)

        var observedProgress: [Double] = []
        for _ in 0..<500 {
            if let value = updater.progress {
                observedProgress.append(value)
            }
            if !updater.isBusy { break }
            try? await Task.sleep(for: .milliseconds(5))
        }

        guard case .downloaded(let savedURL) = updater.state else {
            Issue.record("Expected downloaded state, got \(updater.state)")
            return
        }
        #expect(savedURL.deletingLastPathComponent().resolvingSymlinksInPath() == directory.resolvingSymlinksInPath())
        #expect(savedURL.lastPathComponent.hasPrefix("ArkServer-") && savedURL.pathExtension == "dmg")
        #expect(try Data(contentsOf: savedURL) == payload)
        #expect(!observedProgress.isEmpty)
        #expect((observedProgress.last ?? 0) > 0)
    }

    @Test func installReportsDownloadProgress() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("UpdaterInstallProgressTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }
        let targetAppURL = tempRoot.appendingPathComponent("ArkServer.app", isDirectory: true)
        // 書き込み先の検証は対象アプリが存在することを前提にしている
        try fm.createDirectory(at: targetAppURL, withIntermediateDirectories: true)

        var relaunchCalled = false
        let (updater, defaults, session, suite) = try fixture(
            targetBundleURL: targetAppURL,
            expectedBundleIdentifier: "hr.AllServerForMac"
        ) { _, _ in
            relaunchCalled = true
        }
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }

        // DMGではないデータなので，ダウンロード後のマウントで失敗する（進捗だけを確認する）
        let payload = Data(repeating: 0x5A, count: 64 * 1024)
        UpdateMockProtocol.response = (200, payload, nil)
        UpdateMockProtocol.chunkDelay = 0.03
        defer { UpdateMockProtocol.chunkDelay = 0 }

        let release = try JSONDecoder().decode(AppRelease.self, from: releaseJSON(tag: "v2.0.0"))
        updater.install(release)

        var observedProgress: [Double] = []
        for _ in 0..<500 {
            if case .downloading = updater.state, let value = updater.progress {
                observedProgress.append(value)
            }
            if !updater.isBusy { break }
            try? await Task.sleep(for: .milliseconds(5))
        }

        #expect(!relaunchCalled)
        #expect(!observedProgress.isEmpty)
        #expect((observedProgress.last ?? 0) > 0)
    }

    @Test func formatsGitHubAndCustomReleaseNotesCleanly() throws {
        let githubGenerated = """
        ## What's Changed
        * ci(release): Developer ID署名とApple公証に対応 by @HR0101 in https://github.com/HR0101/ArkServer/pull/70
        * fix(security): 認証オフ時の削除PINにも総当たり制限を適用する by @HR0101 in https://github.com/HR0101/ArkServer/pull/58
        * feat(musicvideo): 曲の拍に合わせて自動編集する機能を追加 by @HR0101 in https://github.com/HR0101/ArkServer/pull/60
        * refactor(musicvideo): プレビューと3つの操作パネルに画面を整理 by @HR0101 in https://github.com/HR0101/ArkServer/pull/67

        ## New Contributors
        * @HR0101 made their first contribution in https://github.com/HR0101/ArkServer/pull/58

        **Full Changelog**: https://github.com/HR0101/ArkServer/compare/v1.0.0...v1.0.1
        """

        let parsed = FormattedReleaseNotes.parse(githubGenerated)
        #expect(parsed.sections.count == 1)
        #expect(parsed.sections[0].title == nil)
        #expect(parsed.changeCount == 4)
        #expect(parsed.compareURL?.absoluteString == "https://github.com/HR0101/ArkServer/compare/v1.0.0...v1.0.1")

        let items = parsed.sections[0].items
        #expect(items.map(\.text) == [
            "曲の拍に合わせて自動編集する機能を追加",
            "認証オフ時の削除PINにも総当たり制限を適用する",
            "プレビューと3つの操作パネルに画面を整理",
            "Developer ID署名とApple公証に対応"
        ])
        #expect(items.map(\.pullNumber) == [60, 58, 67, 70])
        #expect(items[0].kind == .change(.feature))
        #expect(items[1].kind == .change(.fix))
        #expect(items[2].kind == .change(.improvement))
        #expect(items[3].kind == .change(.internalChange))

        let customMarkdown = """
        ## 主な変更点
        - **自動アップデート**に対応しました
        細かな安定性も改善しています。
        """
        let customParsed = FormattedReleaseNotes.parse(customMarkdown)
        #expect(customParsed.sections.count == 1)
        #expect(customParsed.sections[0].title == "主な変更点")
        #expect(customParsed.sections[0].items.count == 2)
    }

    @Test func installAutomaticallyMountsDMGVerifiesAndReplacesAppBundle() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("UpdaterInstallTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let installDir = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        try fm.createDirectory(at: installDir, withIntermediateDirectories: true)
        let targetAppURL = installDir.appendingPathComponent("ArkServer.app", isDirectory: true)
        try makeSignedDummyApp(at: targetAppURL, bundleID: "hr.AllServerForMac", version: "1.0.0", build: "1")

        let dmgURL = tempRoot.appendingPathComponent("ArkServer.dmg")
        try makeDummyReleaseDMG(at: dmgURL, bundleID: "hr.AllServerForMac", version: "2.0.0", build: "2")
        let dmgData = try Data(contentsOf: dmgURL)

        var relaunchedTarget: URL?
        let (updater, defaults, session, suite) = try fixture(
            targetBundleURL: targetAppURL,
            expectedBundleIdentifier: "hr.AllServerForMac"
        ) { target, staged in
            try AppUpdateInstaller.replaceAppBundle(targetBundleURL: target, withStagedBundleURL: staged)
            relaunchedTarget = target
        }
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }

        let release = try JSONDecoder().decode(AppRelease.self, from: releaseJSON(tag: "v2.0.0"))
        UpdateMockProtocol.response = (200, dmgData, nil)

        updater.install(release)
        for _ in 0..<500 {
            if relaunchedTarget != nil { break }
            if case .failed = updater.state { break }
            try? await Task.sleep(for: .milliseconds(20))
        }

        #expect(relaunchedTarget == targetAppURL)
        let updatedPlist = try readInfoPlist(of: targetAppURL)
        #expect(updatedPlist["CFBundleShortVersionString"] as? String == "2.0.0")
        #expect(updatedPlist["CFBundleVersion"] as? String == "2")
        let remainingItems = try fm.contentsOfDirectory(atPath: installDir.path)
        #expect(remainingItems == ["ArkServer.app"])
    }

    @Test func installRejectsBundleIdentifierMismatchAndPreservesExistingApp() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("UpdaterMismatchTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let installDir = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        try fm.createDirectory(at: installDir, withIntermediateDirectories: true)
        let targetAppURL = installDir.appendingPathComponent("ArkServer.app", isDirectory: true)
        try makeSignedDummyApp(at: targetAppURL, bundleID: "hr.AllServerForMac", version: "1.0.0", build: "1")

        let dmgURL = tempRoot.appendingPathComponent("ArkServer.dmg")
        try makeDummyReleaseDMG(at: dmgURL, bundleID: "com.example.UnexpectedApp", version: "2.0.0", build: "2")
        let dmgData = try Data(contentsOf: dmgURL)

        var relaunchCalled = false
        let (updater, defaults, session, suite) = try fixture(
            targetBundleURL: targetAppURL,
            expectedBundleIdentifier: "hr.AllServerForMac"
        ) { _, _ in
            relaunchCalled = true
        }
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }

        let release = try JSONDecoder().decode(AppRelease.self, from: releaseJSON(tag: "v2.0.0"))
        UpdateMockProtocol.response = (200, dmgData, nil)

        updater.install(release)
        await finish(updater)

        #expect(!relaunchCalled)
        guard case .failed(let message) = updater.state else {
            Issue.record("Expected installation failure on bundle ID mismatch")
            return
        }
        #expect(message.contains("識別子"))
        let currentPlist = try readInfoPlist(of: targetAppURL)
        #expect(currentPlist["CFBundleShortVersionString"] as? String == "1.0.0")
    }

    @Test func installRejectsTranslocatedOrNonWritableLocation() async throws {
        let translocatedURL = URL(fileURLWithPath: "/private/var/folders/xx/yy/T/AppTranslocation/ABC/d/ArkServer.app")
        let (updater, defaults, session, suite) = try fixture(
            targetBundleURL: translocatedURL,
            expectedBundleIdentifier: "hr.AllServerForMac"
        )
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }

        let release = try JSONDecoder().decode(AppRelease.self, from: releaseJSON(tag: "v2.0.0"))
        updater.install(release)
        guard case .failed(let message) = updater.state else {
            Issue.record("Expected non-writable location failure")
            return
        }
        #expect(message.contains("アプリケーション"))
        #expect(updater.availableRelease == release)
    }

    @Test func launchReplacementScriptWaitsForProcessExitAndSwapsBundle() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("UpdaterScriptTests-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let targetAppURL = tempRoot.appendingPathComponent("ArkServer.app", isDirectory: true)
        let stagedAppURL = tempRoot.appendingPathComponent(".ArkServer-update-test.app", isDirectory: true)
        try makeSignedDummyApp(at: targetAppURL, bundleID: "hr.AllServerForMac", version: "1.0.0", build: "1")
        try makeSignedDummyApp(at: stagedAppURL, bundleID: "hr.AllServerForMac", version: "2.1.0", build: "3")

        let sleeper = Process()
        sleeper.executableURL = URL(fileURLWithPath: "/bin/sleep")
        sleeper.arguments = ["0.2"]
        try sleeper.run()

        // 前回の失敗の目印が残っていても，成功したら消える
        let logDirectory = tempRoot.appendingPathComponent("Logs", isDirectory: true)
        try fm.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        let markerURL = logDirectory.appendingPathComponent(AppUpdateInstaller.failureMarkerName)
        try Data("古い失敗".utf8).write(to: markerURL)

        try AppUpdateInstaller.launchReplacementScriptAndRelaunch(
            targetBundleURL: targetAppURL,
            stagedBundleURL: stagedAppURL,
            waitingForPID: sleeper.processIdentifier,
            reopen: false,
            logDirectory: logDirectory
        )

        // 入れ替えの完了は，「版が変わる」→「ログに完了を書く」→「失敗の目印を消す」の順に進む。
        // 版が変わった直後に調べると，ログがまだ無いことがある(動作の遅い CI で起きた)。
        // そのため，3 つとも揃うまで待つ。最長 10 秒。
        let logURL = logDirectory.appendingPathComponent(AppUpdateInstaller.updateLogName)
        var updatedVersion: String?
        var log = ""
        for _ in 0..<200 {
            if !fm.fileExists(atPath: stagedAppURL.path),
               let plist = try? readInfoPlist(of: targetAppURL),
               let version = plist["CFBundleShortVersionString"] as? String,
               version == "2.1.0" {
                updatedVersion = version
                log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
                if log.contains("入れ替えが完了しました"), !fm.fileExists(atPath: markerURL.path) { break }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(updatedVersion == "2.1.0")
        #expect(!fm.fileExists(atPath: markerURL.path), "成功したら，前回の失敗の目印を消す")
        #expect(log.contains("入れ替えが完了しました"), "ログ: \(log)")
    }

    // MARK: - #75 署名の主体と SHA-256

    @Test func signingRequirementPinsTheTeamAndBundleIdentifier() {
        let requirement = AppUpdateInstaller.signingRequirement(teamIdentifier: "FDKP7YY7G8", bundleIdentifier: "hr.AllServerForMac")
        #expect(requirement == #"identifier "hr.AllServerForMac" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = "FDKP7YY7G8""#)
        #expect(AppUpdateInstaller.signingRequirement(teamIdentifier: "FDKP7YY7G8", bundleIdentifier: nil)?.hasPrefix("anchor apple generic") == true)
        // 引用符などを含む値で，要件を書き換えさせない
        #expect(AppUpdateInstaller.signingRequirement(teamIdentifier: #"X" or anchor apple"#, bundleIdentifier: nil) == nil)
        #expect(AppUpdateInstaller.signingRequirement(teamIdentifier: "FDKP7YY7G8", bundleIdentifier: #"a" or "b"#) == nil)
        #expect(AppUpdateInstaller.signingRequirement(teamIdentifier: "", bundleIdentifier: nil) == nil)
    }

    /// 本物の配布版（この Mac に入っていて，このチームの Developer ID で署名されている場合だけ）に対して，
    /// 組み立てた要件が受け入れられ，別のチームや別の識別子は拒否されることを確かめる．
    /// 要件の書き方を誤ると，正規の更新がすべて失敗するため。
    @Test(.enabled(if: Self.installedReleaseIsSignedByTheTrustedTeam()))
    func signingRequirementAcceptsTheRealReleaseAndRejectsOthers() throws {
        let app = Self.installedReleaseURL.path
        func verify(team: String, bundleID: String) throws -> Int32 {
            let requirement = try #require(AppUpdateInstaller.signingRequirement(teamIdentifier: team, bundleIdentifier: bundleID))
            return try AppUpdateInstaller.runCommand("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=\(requirement)", app]).status
        }
        #expect(try verify(team: AppUpdateInstaller.trustedTeamIdentifier, bundleID: "hr.AllServerForMac") == 0)
        #expect(try verify(team: "AAAAAAAAAA", bundleID: "hr.AllServerForMac") != 0)
        #expect(try verify(team: AppUpdateInstaller.trustedTeamIdentifier, bundleID: "com.example.evil") != 0)
    }

    private nonisolated static let installedReleaseURL = URL(fileURLWithPath: "/Applications/ArkServer.app")

    private nonisolated static func installedReleaseIsSignedByTheTrustedTeam() -> Bool {
        guard FileManager.default.fileExists(atPath: installedReleaseURL.path),
              let output = try? AppUpdateInstaller.runCommand("/usr/bin/codesign", ["-dv", installedReleaseURL.path]) else { return false }
        return output.stderr.contains("TeamIdentifier=\(AppUpdateInstaller.trustedTeamIdentifier)")
    }

    @Test func releaseDigestIsReadFromTheAssetAndValidated() throws {
        let hex = String(repeating: "ab", count: 32)
        func downloadDigest(_ digest: String?) throws -> String? {
            try JSONDecoder().decode(AppRelease.self, from: releaseJSON(digest: digest)).downloadDigest
        }
        #expect(try downloadDigest("sha256:\(hex)") == hex)
        #expect(try downloadDigest("SHA256:\(hex.uppercased())") == hex)
        #expect(try downloadDigest(nil) == nil, "古いリリースには無い")
        #expect(try downloadDigest("sha256:abc") == nil)
        #expect(try downloadDigest("md5:\(hex)") == nil)
        #expect(try downloadDigest("sha256:" + String(repeating: "zz", count: 32)) == nil)
    }

    @Test func sha256MatchesKnownVectorsAndStreamsLargeFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("UpdaterDigest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let small = dir.appendingPathComponent("abc.bin")
        try Data("abc".utf8).write(to: small)
        #expect(try AppUpdateInstaller.sha256Hex(of: small) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        // 読み込みの塊（1MiB）をまたぐ大きさ
        let large = dir.appendingPathComponent("large.bin")
        let bytes = Data((0..<(3 * 1024 * 1024 + 17)).map { UInt8($0 % 251) })
        try bytes.write(to: large)
        let expected = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(try AppUpdateInstaller.sha256Hex(of: large) == expected)

        try AppUpdateInstaller.verifyDigest(of: small, expected: nil)
        try AppUpdateInstaller.verifyDigest(of: small, expected: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(throws: AppUpdateError.digestMismatch) {
            try AppUpdateInstaller.verifyDigest(of: small, expected: String(repeating: "0", count: 64))
        }
    }

    private struct InstallScenario {
        let root: URL
        let installDir: URL
        let targetAppURL: URL
        let dmgURL: URL
        let dmgData: Data
    }

    private func makeInstallScenario(dmgBundleID: String = "hr.AllServerForMac") throws -> InstallScenario {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("UpdaterScenario-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let installDir = root.appendingPathComponent("Applications", isDirectory: true)
        try fm.createDirectory(at: installDir, withIntermediateDirectories: true)
        let targetAppURL = installDir.appendingPathComponent("ArkServer.app", isDirectory: true)
        try makeSignedDummyApp(at: targetAppURL, bundleID: "hr.AllServerForMac", version: "1.0.0", build: "1")
        let dmgURL = root.appendingPathComponent("ArkServer.dmg")
        try makeDummyReleaseDMG(at: dmgURL, bundleID: dmgBundleID, version: "2.0.0", build: "2")
        return InstallScenario(root: root, installDir: installDir, targetAppURL: targetAppURL, dmgURL: dmgURL, dmgData: try Data(contentsOf: dmgURL))
    }

    @Test func installRejectsADownloadThatDoesNotMatchThePublishedDigest() async throws {
        let scenario = try makeInstallScenario()
        defer { try? FileManager.default.removeItem(at: scenario.root) }
        var relaunchCalled = false
        let (updater, defaults, session, suite) = try fixture(
            targetBundleURL: scenario.targetAppURL, expectedBundleIdentifier: "hr.AllServerForMac"
        ) { _, _ in relaunchCalled = true }
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }

        // 公開された値は，別のファイルのもの（配布物がすり替えられた状況）
        let wrong = SHA256.hash(data: Data("tampered".utf8)).map { String(format: "%02x", $0) }.joined()
        let release = try JSONDecoder().decode(AppRelease.self, from: releaseJSON(digest: "sha256:\(wrong)"))
        UpdateMockProtocol.response = (200, scenario.dmgData, nil)

        updater.install(release)
        await finish(updater)

        #expect(!relaunchCalled)
        guard case .failed(let message) = updater.state else {
            Issue.record("SHA-256 が一致しないときは失敗になるはず")
            return
        }
        #expect(message.contains("SHA-256"))
        #expect(try readInfoPlist(of: scenario.targetAppURL)["CFBundleShortVersionString"] as? String == "1.0.0")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scenario.installDir.path) == ["ArkServer.app"], "ステージの残骸を残さない")
    }

    @Test func installAcceptsADownloadThatMatchesThePublishedDigest() async throws {
        let scenario = try makeInstallScenario()
        defer { try? FileManager.default.removeItem(at: scenario.root) }
        var relaunchedTarget: URL?
        let (updater, defaults, session, suite) = try fixture(
            targetBundleURL: scenario.targetAppURL, expectedBundleIdentifier: "hr.AllServerForMac"
        ) { target, staged in
            try AppUpdateInstaller.replaceAppBundle(targetBundleURL: target, withStagedBundleURL: staged)
            relaunchedTarget = target
        }
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }

        let digest = SHA256.hash(data: scenario.dmgData).map { String(format: "%02x", $0) }.joined()
        let release = try JSONDecoder().decode(AppRelease.self, from: releaseJSON(digest: "sha256:\(digest)"))
        UpdateMockProtocol.response = (200, scenario.dmgData, nil)

        updater.install(release)
        for _ in 0..<500 {
            if relaunchedTarget != nil { break }
            if case .failed = updater.state { break }
            try? await Task.sleep(for: .milliseconds(20))
        }

        #expect(relaunchedTarget == scenario.targetAppURL)
        #expect(try readInfoPlist(of: scenario.targetAppURL)["CFBundleShortVersionString"] as? String == "2.0.0")
    }

    private final class CommandLog: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func append(_ name: String) { lock.withLock { names.append(name) } }
        var all: [String] { lock.withLock { names } }
    }

    private func spyRunner(_ log: CommandLog) -> AppUpdateInstaller.CommandRunner {
        { executable, arguments in
            log.append(URL(fileURLWithPath: executable).lastPathComponent)
            return try AppUpdateInstaller.runCommand(executable, arguments)
        }
    }

    @Test func signatureIsVerifiedBeforeTheQuarantineAttributeIsRemoved() throws {
        let scenario = try makeInstallScenario()
        defer { try? FileManager.default.removeItem(at: scenario.root) }
        let log = CommandLog()

        let staged = try AppUpdateInstaller.stageUpdate(
            fromDMG: scenario.dmgURL,
            targetBundleURL: scenario.targetAppURL,
            expectedBundleIdentifier: "hr.AllServerForMac",
            trustedTeamIdentifier: nil,
            runner: spyRunner(log)
        )
        defer { try? FileManager.default.removeItem(at: staged) }

        let names = log.all
        let codesign = try #require(names.firstIndex(of: "codesign"))
        let xattr = try #require(names.firstIndex(of: "xattr"))
        #expect(codesign < xattr, "署名の検証より前に，検疫属性を外さない: \(names)")
    }

    @Test func appNotSignedByTheTrustedTeamIsRejectedBeforeAnythingIsTrusted() throws {
        let scenario = try makeInstallScenario()
        defer { try? FileManager.default.removeItem(at: scenario.root) }
        let log = CommandLog()

        // ダミーのアプリはアドホック署名なので，信頼するチームの Developer ID ではない
        var thrown: AppUpdateError?
        do {
            _ = try AppUpdateInstaller.stageUpdate(
                fromDMG: scenario.dmgURL,
                targetBundleURL: scenario.targetAppURL,
                expectedBundleIdentifier: "hr.AllServerForMac",
                trustedTeamIdentifier: AppUpdateInstaller.trustedTeamIdentifier,
                runner: spyRunner(log)
            )
        } catch {
            thrown = error as? AppUpdateError
        }
        guard case .signatureVerificationFailed? = thrown else {
            Issue.record("署名者が違うときは signatureVerificationFailed になるはず: \(String(describing: thrown))")
            return
        }
        #expect(!log.all.contains("xattr"), "検証に通らなかったアプリの検疫属性は外さない")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scenario.installDir.path) == ["ArkServer.app"], "ステージしたコピーを残さない")
    }

    @Test func installRejectsAnAppFromAnotherSignerWhenTheTeamIsPinned() async throws {
        let scenario = try makeInstallScenario()
        defer { try? FileManager.default.removeItem(at: scenario.root) }
        var relaunchCalled = false
        let (updater, defaults, session, suite) = try fixture(
            targetBundleURL: scenario.targetAppURL,
            expectedBundleIdentifier: "hr.AllServerForMac",
            trustedTeamIdentifier: AppUpdateInstaller.trustedTeamIdentifier
        ) { _, _ in relaunchCalled = true }
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }

        let release = try JSONDecoder().decode(AppRelease.self, from: releaseJSON())
        UpdateMockProtocol.response = (200, scenario.dmgData, nil)
        updater.install(release)
        await finish(updater)

        #expect(!relaunchCalled)
        guard case .failed(let message) = updater.state else {
            Issue.record("別の署名者のアプリは失敗になるはず")
            return
        }
        #expect(message.contains("署名"))
        #expect(try readInfoPlist(of: scenario.targetAppURL)["CFBundleShortVersionString"] as? String == "1.0.0")
    }

    // MARK: - #85 終了・ログ・残骸

    @Test func installRefusesWhileWorkIsRunningAndLeavesNoStagedApp() async throws {
        let scenario = try makeInstallScenario()
        defer { try? FileManager.default.removeItem(at: scenario.root) }
        var relaunchCalled = false
        let (updater, defaults, session, suite) = try fixture(
            targetBundleURL: scenario.targetAppURL, expectedBundleIdentifier: "hr.AllServerForMac"
        ) { _, _ in relaunchCalled = true }
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }
        updater.activeWorkProvider = { "シーン抽出の書き出し" }

        let release = try JSONDecoder().decode(AppRelease.self, from: releaseJSON())
        UpdateMockProtocol.response = (200, scenario.dmgData, nil)
        updater.install(release)
        await finish(updater)

        #expect(!relaunchCalled, "書き出しの実行中は，アプリを終了させる更新を始めない")
        guard case .failed(let message) = updater.state else {
            Issue.record("作業中は失敗になるはず")
            return
        }
        #expect(message.contains("シーン抽出の書き出し"))
        #expect(try readInfoPlist(of: scenario.targetAppURL)["CFBundleShortVersionString"] as? String == "1.0.0")
        #expect(try FileManager.default.contentsOfDirectory(atPath: scenario.installDir.path) == ["ArkServer.app"])
    }

    @Test func replacementScriptRecordsAFailureWhenTheAppDoesNotQuit() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("UpdaterScriptTimeout-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let target = root.appendingPathComponent("ArkServer.app", isDirectory: true)
        let staged = root.appendingPathComponent(".ArkServer-update-test.app", isDirectory: true)
        try makeSignedDummyApp(at: target, bundleID: "hr.AllServerForMac", version: "1.0.0", build: "1")
        try makeSignedDummyApp(at: staged, bundleID: "hr.AllServerForMac", version: "2.0.0", build: "2")
        let logDirectory = root.appendingPathComponent("Logs", isDirectory: true)

        // 終了しないプロセスを待たせ，待つ上限を 0.5 秒にする
        let stubborn = Process()
        stubborn.executableURL = URL(fileURLWithPath: "/bin/sleep")
        stubborn.arguments = ["30"]
        try stubborn.run()
        defer { stubborn.terminate() }

        try AppUpdateInstaller.launchReplacementScriptAndRelaunch(
            targetBundleURL: target, stagedBundleURL: staged, waitingForPID: stubborn.processIdentifier,
            reopen: false, logDirectory: logDirectory, waitLimitTenths: 5
        )

        let markerURL = logDirectory.appendingPathComponent(AppUpdateInstaller.failureMarkerName)
        for _ in 0..<200 where !fm.fileExists(atPath: markerURL.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        let reason = try #require(AppUpdateInstaller.readAndClearFailureMarker(in: logDirectory))
        #expect(reason.contains("終了しなかった"))
        let log = try String(contentsOf: logDirectory.appendingPathComponent(AppUpdateInstaller.updateLogName), encoding: .utf8)
        #expect(log.contains("失敗"))
        // 元のアプリはそのままで，ステージの残骸は消える
        for _ in 0..<100 where fm.fileExists(atPath: staged.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!fm.fileExists(atPath: staged.path))
        #expect(try readInfoPlist(of: target)["CFBundleShortVersionString"] as? String == "1.0.0")
        #expect(AppUpdateInstaller.readAndClearFailureMarker(in: logDirectory) == nil, "目印は一度読んだら消える")
    }

    @Test func replacementScriptKeepsTheErrorOutputWhenTheSwapFails() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("UpdaterScriptSwapFail-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        // 入れ替える対象のアプリが無い（移動された，など）
        let target = root.appendingPathComponent("ArkServer.app", isDirectory: true)
        let staged = root.appendingPathComponent(".ArkServer-update-test.app", isDirectory: true)
        try makeSignedDummyApp(at: staged, bundleID: "hr.AllServerForMac", version: "2.0.0", build: "2")
        let logDirectory = root.appendingPathComponent("Logs", isDirectory: true)

        let quick = Process()
        quick.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try quick.run()
        quick.waitUntilExit()

        try AppUpdateInstaller.launchReplacementScriptAndRelaunch(
            targetBundleURL: target, stagedBundleURL: staged, waitingForPID: quick.processIdentifier,
            reopen: false, logDirectory: logDirectory
        )
        let markerURL = logDirectory.appendingPathComponent(AppUpdateInstaller.failureMarkerName)
        for _ in 0..<200 where !fm.fileExists(atPath: markerURL.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        let reason = try #require(AppUpdateInstaller.readAndClearFailureMarker(in: logDirectory))
        #expect(reason.contains("入れ替えに失敗"))
        let log = try String(contentsOf: logDirectory.appendingPathComponent(AppUpdateInstaller.updateLogName), encoding: .utf8)
        #expect(log.contains("No such file"), "mv のエラー出力がログに残る: \(log)")
        for _ in 0..<100 where fm.fileExists(atPath: staged.path) {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!fm.fileExists(atPath: staged.path), "失敗したら，ステージを掃除する")
    }

    @Test func cleanupRemovesOnlyLeftoversOfTheUpdater() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("UpdaterCleanup-\(UUID().uuidString)", isDirectory: true)
        let installDir = root.appendingPathComponent("Applications", isDirectory: true)
        let tempDir = root.appendingPathComponent("tmp", isDirectory: true)
        try fm.createDirectory(at: installDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let target = installDir.appendingPathComponent("ArkServer.app", isDirectory: true)
        let remove = [".ArkServer-update-AAA.app", ".ArkServer-backup-BBB.app"].map { installDir.appendingPathComponent($0) }
            + ["ArkServerUpdateStage-1", "ArkServerDownload-2"].map { tempDir.appendingPathComponent($0) }
        let keep = ["ArkServer.app", ".OtherApp-update-X.app", ".ArkServer-update-notes.txt", "Keep"].map { installDir.appendingPathComponent($0) }
            + [tempDir.appendingPathComponent("Unrelated")]
        for url in remove + keep { try fm.createDirectory(at: url, withIntermediateDirectories: true) }

        // 新しいもの（更新が進行中かもしれない）は消さない
        #expect(AppUpdateInstaller.cleanupLeftovers(targetBundleURL: target, temporaryDirectory: tempDir, minimumAge: 3600) == 0)
        for url in remove + keep { #expect(fm.fileExists(atPath: url.path)) }

        #expect(AppUpdateInstaller.cleanupLeftovers(targetBundleURL: target, temporaryDirectory: tempDir, minimumAge: 0) == 4)
        for url in remove { #expect(!fm.fileExists(atPath: url.path), "\(url.lastPathComponent) は消える") }
        for url in keep { #expect(fm.fileExists(atPath: url.path), "\(url.lastPathComponent) は残る") }
    }

    @Test func startupMaintenanceReportsAPreviousFailureOnce() throws {
        let fm = FileManager.default
        let logDirectory = fm.temporaryDirectory.appendingPathComponent("UpdaterStartup-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: logDirectory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: logDirectory) }
        let (updater, defaults, session, suite) = try fixture(logDirectory: logDirectory)
        defer { defaults.removePersistentDomain(forName: suite); session.invalidateAndCancel() }

        #expect(updater.performStartupMaintenance() == false, "失敗の記録が無ければ，何も知らせない")
        #expect(updater.state == .idle)

        try Data("アプリの入れ替えに失敗しました．\n".utf8)
            .write(to: logDirectory.appendingPathComponent(AppUpdateInstaller.failureMarkerName))
        #expect(updater.performStartupMaintenance() == true)
        guard case .failed(let message) = updater.state else {
            Issue.record("前回の失敗を .failed で知らせるはず")
            return
        }
        #expect(message.contains("アプリの入れ替えに失敗しました"))
        #expect(message.contains(AppUpdateInstaller.updateLogName), "ログの場所を示す")
        #expect(updater.performStartupMaintenance() == false, "一度知らせたら，目印は消える")
    }

    private func fixture(
        targetBundleURL: URL = Bundle.main.bundleURL,
        expectedBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        downloadsDirectory: URL? = nil,
        trustedTeamIdentifier: String? = nil,
        logDirectory: URL? = nil,
        relaunchHandler: AppUpdater.RelaunchHandler? = nil
    ) throws -> (AppUpdater, UserDefaults, URLSession, String) {
        let suite = "UpdaterTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UpdateMockProtocol.self]
        let session = URLSession(configuration: configuration)
        let updater = AppUpdater(
            defaults: defaults,
            session: session,
            version: "1.0",
            build: "1",
            presentsWindows: false,
            targetBundleURL: targetBundleURL,
            expectedBundleIdentifier: expectedBundleIdentifier,
            relaunchHandler: relaunchHandler,
            downloadsDirectory: downloadsDirectory,
            trustedTeamIdentifier: trustedTeamIdentifier,
            logDirectory: logDirectory ?? FileManager.default.temporaryDirectory
                .appendingPathComponent("UpdaterLogs-\(UUID().uuidString)", isDirectory: true)
        )
        return (updater, defaults, session, suite)
    }

    /// 更新の完了を待つ上限（10 ミリ秒 × 3,000 回 = 30 秒）。
    private let updateFinishTimeoutTicks = 3_000

    private func finish(_ updater: AppUpdater) async {
        // 終わったらすぐ返るので，上限は長めでよい。5 秒だと，DMG を開く hdiutil が，
        // 全体のテストを動かしている最中の負荷で間に合わず，まれに「タイムアウト」で落ちていた。
        for _ in 0..<updateFinishTimeoutTicks {
            if !updater.isBusy { return }
            try? await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Update check timed out")
    }

    private func finishInstall(_ updater: AppUpdater) async {
        for _ in 0..<1000 {
            switch updater.state {
            case .downloading:
                try? await Task.sleep(for: .milliseconds(20))
            case .installing:
                // Wait until either failed or operation finishes
                try? await Task.sleep(for: .milliseconds(20))
            default:
                return
            }
        }
    }

    private func makeSignedDummyApp(at appURL: URL, bundleID: String, version: String, build: String) throws {
        let fm = FileManager.default
        let contentsURL = appURL.appendingPathComponent("Contents", isDirectory: true)
        let macOSURL = contentsURL.appendingPathComponent("MacOS", isDirectory: true)
        try fm.createDirectory(at: macOSURL, withIntermediateDirectories: true)

        let executableURL = macOSURL.appendingPathComponent("ArkServer")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executableURL)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)

        let plist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleName": "Ark Server",
            "CFBundleExecutable": "ArkServer",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": version,
            "CFBundleVersion": build
        ]
        let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try plistData.write(to: contentsURL.appendingPathComponent("Info.plist"))

        let sign = try AppUpdateInstaller.runCommand("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", appURL.path])
        try #require(sign.status == 0, "codesign failed: \(sign.stderr)")
    }

    private func makeDummyReleaseDMG(at dmgURL: URL, bundleID: String, version: String, build: String) throws {
        let fm = FileManager.default
        let stagingDir = dmgURL.deletingLastPathComponent().appendingPathComponent("DMGStaging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let appURL = stagingDir.appendingPathComponent("ArkServer.app", isDirectory: true)
        try makeSignedDummyApp(at: appURL, bundleID: bundleID, version: version, build: build)
        try fm.createSymbolicLink(atPath: stagingDir.appendingPathComponent("Applications").path, withDestinationPath: "/Applications")

        let create = try AppUpdateInstaller.runCommand(
            "/usr/bin/hdiutil",
            ["create", "-volname", "Ark Server", "-srcfolder", stagingDir.path, "-ov", "-format", "UDZO", dmgURL.path]
        )
        try #require(create.status == 0, "hdiutil create failed: \(create.stderr)")
    }

    private func readInfoPlist(of appURL: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: appURL.appendingPathComponent("Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        return try #require(plist as? [String: Any])
    }

    private func releaseJSON(tag: String = "v2.0.0", digest: String? = nil) -> Data {
        let digestField = digest.map { #","digest":"\#($0)""# } ?? ""
        return Data("""
        {"tag_name":"\(tag)","html_url":"https://github.com/HR0101/ArkServer/releases/tag/\(tag)",
         "body":"Release notes","draft":false,"prerelease":false,
         "assets":[{"name":"ArkServer.dmg","browser_download_url":"https://github.com/HR0101/ArkServer/releases/download/\(tag)/ArkServer.dmg"\(digestField)}]}
        """.utf8)
    }
}

private final class UpdateMockProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var response: (Int, Data, Error?) = (200, Data(), nil)
    nonisolated(unsafe) static var chunkDelay: TimeInterval = 0
    private let lock = NSLock()
    private var isStopped = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let (status, data, error) = Self.response
        let delay = Self.chunkDelay
        if let error { client?.urlProtocol(self, didFailWithError: error); return }
        let headers = delay > 0 && !data.isEmpty ? ["Content-Length": "\(data.count)"] : nil
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        guard delay > 0, data.count > 1 else {
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let split = data.count / 2
        client?.urlProtocol(self, didLoad: data.prefix(split))
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.lock.withLock({ !self.isStopped }) else { return }
            self.client?.urlProtocol(self, didLoad: data.suffix(from: split))
            self.client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() {
        lock.withLock { isStopped = true }
    }
}
