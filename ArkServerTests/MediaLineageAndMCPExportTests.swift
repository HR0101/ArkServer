import Foundation
import Testing
@testable import ArkServer

/// メディア系譜追跡（#136）、FCPXML/EDL 書き出し・ローカル MCP サーバー（#137）。
struct MediaLineageAndMCPExportTests {
  private func makeSampleRecipe(title: String = "Summer & Live <Mix>") -> (recipe: MediaRecipe, src1: UUID, src2: UUID) {
    let src1 = UUID()
    let src2 = UUID()
    let cutPlan = CutPlan(
      cuts: [
        PlannedCut(videoID: src1, sourceStart: 1.5, duration: 2.0, timelineStart: 0.0, intensity: .medium),
        PlannedCut(videoID: src2, sourceStart: 4.0, duration: 3.0, timelineStart: 2.0, intensity: .intense),
        PlannedCut(videoID: src1, sourceStart: 8.0, duration: 1.5, timelineStart: 5.0, intensity: .calm)
      ],
      duration: 6.5
    )
    let recipe = MediaRecipe.from(
      cutPlan: cutPlan,
      title: title,
      sourceFilenames: [src1: "camA & 1.mp4", src2: "camB \"main\".mp4"],
      render: MusicVideoRenderSettings(width: 1920, height: 1080, framesPerSecond: 30)
    )
    return (recipe, src1, src2)
  }

  @Test @MainActor
  func lineageStorePersistsTraversesAncestorsAndGuardsCycles() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("LineageStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let (recipe, src1, src2) = makeSampleRecipe()
    let clipID = UUID()
    let mvID = UUID()

    let store = MediaLineageStore(rootURL: root, persistenceEnabled: true)
    store.upsert(MediaLineageRecord(
      outputVideoID: clipID,
      outputFilename: "clip1.mp4",
      parentVideoIDs: [src1],
      recipe: MediaRecipe(
        kind: .sceneClip,
        title: "Scene Clip",
        frameRate: 30,
        width: 1920,
        height: 1080,
        audioSourcePath: nil,
        segments: [MediaSourceSegment(sourceVideoID: src1, sourceFilename: "camA.mp4", sourceStartSeconds: 1, durationSeconds: 2, timelineStartSeconds: 0)],
        parameters: ["preset": "action"],
        createdAt: Date(timeIntervalSince1970: 100)
      )
    ))
    store.upsert(MediaLineageRecord(
      outputVideoID: mvID,
      outputFilename: "final_mv.mp4",
      parentVideoIDs: [clipID, src2],
      recipe: recipe
    ))

    #expect(store.derivedRecords(fromSourceVideoID: clipID).map(\.outputVideoID) == [mvID])
    let ancestors = Set(store.ancestorVideoIDs(of: mvID))
    #expect(ancestors == [clipID, src1, src2])

    // 永続化ファイルから再読込できる。
    let reloaded = MediaLineageStore(rootURL: root, persistenceEnabled: true)
    #expect(reloaded.records.count == 2)
    #expect(reloaded.record(forOutputVideoID: mvID)?.outputFilename == "final_mv.mp4")

    // 循環参照が含まれる壊れたグラフでも無限ループしない。
    let cyclicA = UUID()
    let cyclicB = UUID()
    let cyclicRecords = [
      MediaLineageRecord(outputVideoID: cyclicA, outputFilename: "a.mp4", parentVideoIDs: [cyclicB], recipe: recipe),
      MediaLineageRecord(outputVideoID: cyclicB, outputFilename: "b.mp4", parentVideoIDs: [cyclicA], recipe: recipe)
    ]
    let cyclicAncestors = MediaLineageStore.ancestorVideoIDs(of: cyclicA, in: cyclicRecords)
    #expect(cyclicAncestors == [cyclicB])
  }

  @Test func timelineExporterGeneratesValidFCPXMLAndCMX3600EDL() throws {
    #expect(TimelineExporter.smpteTimecode(seconds: 0, fps: 30) == "00:00:00:00")
    #expect(TimelineExporter.smpteTimecode(seconds: 65.5, fps: 30) == "00:01:05:15")

    let (recipe, _, _) = makeSampleRecipe()

    let edl = TimelineExporter.exportEDL(recipe: recipe)
    #expect(edl.contains("TITLE: Summer & Live <Mix>"))
    #expect(edl.contains("FCM: NON-DROP FRAME"))
    #expect(edl.contains("001  AX       V     C        00:00:01:15 00:00:03:15 00:00:00:00 00:00:02:00"))
    #expect(edl.contains("003  AX       V     C        00:00:08:00 00:00:09:15 00:00:05:00 00:00:06:15"))
    #expect(edl.contains("* FROM CLIP NAME: camA & 1.mp4"))

    // 特殊文字を含むタイトル・ファイル名でも valid な XML としてパースできる。
    let fcpxml = TimelineExporter.exportFCPXML(recipe: recipe)
    let xmlDoc = try XMLDocument(xmlString: fcpxml, options: [])
    #expect(xmlDoc.rootElement()?.name == "fcpxml")
    let assets = try xmlDoc.nodes(forXPath: "//asset")
    // src1 は2カットで使われているため <asset> は重複せず 2 つだけ生成される。
    #expect(assets.count == 2)
    let clips = try xmlDoc.nodes(forXPath: "//asset-clip")
    #expect(clips.count == 3)
  }

  @Test func localMCPServerHandlesProtocolToolsResourcesAndErrors() throws {
    let (recipe, src1, _) = makeSampleRecipe(title: "MCPRecipe")
    let mvID = UUID()
    let albumID = UUID()

    let videoA = VideoItem(
      id: src1,
      originalFilename: "Concert_Alpha.mp4",
      internalFilename: "Concert_Alpha.mp4",
      duration: 60,
      importDate: Date(timeIntervalSince1970: 100),
      creationDate: nil,
      fileHash: "ha"
    )
    let videoMV = VideoItem(
      id: mvID,
      originalFilename: "MV_Export.mp4",
      internalFilename: "MV_Export.mp4",
      duration: 6.5,
      importDate: Date(timeIntervalSince1970: 200),
      creationDate: nil,
      fileHash: "hb"
    )
    let album = Album(id: albumID, name: "Live", videoIDs: [src1, mvID], type: .video)
    let record = MediaLineageRecord(outputVideoID: mvID, outputFilename: "MV_Export.mp4", recipe: recipe)

    let server = LocalMCPServer(
      librarySnapshot: { LibrarySnapshotData(videos: [videoA, videoMV], albums: [album]) },
      lineageSnapshot: { [record] }
    )

    func call(_ payload: [String: Any]) throws -> [String: Any] {
      let data = try JSONSerialization.data(withJSONObject: payload)
      let replyData = try #require(server.handleJSON(data))
      return try #require(try JSONSerialization.jsonObject(with: replyData) as? [String: Any])
    }

    // initialize & ping
    let initResp = try call(["jsonrpc": "2.0", "id": 1, "method": "initialize"])
    let initResult = try #require(initResp["result"] as? [String: Any])
    // 版を求めなければ最新を返す。
    #expect(initResult["protocolVersion"] as? String == LocalMCPServer.supportedProtocolVersions.first)

    let pingResp = try call(["jsonrpc": "2.0", "id": 2, "method": "ping"])
    #expect(pingResp["result"] != nil)

    // tools/list
    let toolsList = try call(["jsonrpc": "2.0", "id": 3, "method": "tools/list"])
    let tools = try #require((toolsList["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    #expect(tools.count == 4)

    // tools/call search_library
    let searchResp = try call([
      "jsonrpc": "2.0",
      "id": 4,
      "method": "tools/call",
      "params": [
        "name": "search_library",
        "arguments": ["query": "Concert"]
      ]
    ])
    let searchText = try #require((((searchResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first)?["text"] as? String)
    #expect(searchText.contains("Concert_Alpha.mp4"))
    #expect(!searchText.contains("MV_Export.mp4"))

    // tools/call get_media_lineage & export_timeline (FCPXML)
    let lineageResp = try call([
      "jsonrpc": "2.0",
      "id": 5,
      "method": "tools/call",
      "params": [
        "name": "get_media_lineage",
        "arguments": ["videoID": mvID.uuidString]
      ]
    ])
    let lineageText = try #require((((lineageResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first)?["text"] as? String)
    #expect(lineageText.contains(src1.uuidString))

    let exportResp = try call([
      "jsonrpc": "2.0",
      "id": 6,
      "method": "tools/call",
      "params": [
        "name": "export_timeline",
        "arguments": ["outputVideoID": mvID.uuidString, "format": "fcpxml"]
      ]
    ])
    let exportedXML = try #require((((exportResp["result"] as? [String: Any])?["content"] as? [[String: Any]])?.first)?["text"] as? String)
    #expect(exportedXML.contains("<fcpxml version=\"1.10\">"))

    // resources/list & resources/read
    let readResp = try call([
      "jsonrpc": "2.0",
      "id": 7,
      "method": "resources/read",
      "params": ["uri": "arkserver://library/summary"]
    ])
    let contents = try #require((readResp["result"] as? [String: Any])?["contents"] as? [[String: Any]])
    let summaryText = try #require(contents.first?["text"] as? String)
    #expect(summaryText.contains("\"totalVideos\":2"))

    // エラー処理（不正 JSON / 未知メソッド / パラメータ不備）
    let parseErrData = try #require(server.handleJSON(Data("{bad".utf8)))
    let parseErrObj = try #require(try JSONSerialization.jsonObject(with: parseErrData) as? [String: Any])
    #expect((parseErrObj["error"] as? [String: Any])?["code"] as? Int == -32700)

    let unknownMethodResp = try call(["jsonrpc": "2.0", "id": 8, "method": "nope"])
    #expect((unknownMethodResp["error"] as? [String: Any])?["code"] as? Int == -32601)

    let badParamResp = try call([
      "jsonrpc": "2.0",
      "id": 9,
      "method": "tools/call",
      "params": ["name": "export_timeline", "arguments": ["outputVideoID": "not-uuid", "format": "fcpxml"]]
    ])
    #expect((badParamResp["error"] as? [String: Any])?["code"] as? Int == -32602)
  }

  @Test func localMCPServerNegotiatesVersionAndIgnoresNotifications() throws {
    let server = LocalMCPServer(librarySnapshot: { LibrarySnapshotData(videos: [], albums: []) })

    func call(_ payload: Any) throws -> [String: Any]? {
      let data = try JSONSerialization.data(withJSONObject: payload)
      guard let reply = server.handleJSON(data) else { return nil }
      return try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
    }

    // 対応している版を求められたら，その版で答える。
    let old = try #require(try call(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2024-11-05"]]))
    #expect((old["result"] as? [String: Any])?["protocolVersion"] as? String == "2024-11-05")
    // 知らない版なら最新で答える。
    let future = try #require(try call(["jsonrpc": "2.0", "id": 2, "method": "initialize", "params": ["protocolVersion": "2099-01-01"]]))
    #expect((future["result"] as? [String: Any])?["protocolVersion"] as? String == LocalMCPServer.supportedProtocolVersions.first)

    // 通知（id なし）には応答しない（HTTP では 202）。
    #expect(try call(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
    #expect(try call(["jsonrpc": "2.0", "method": "unknown/notification"]) == nil)

    // 一括（配列）の要求は受け付けない。
    let batch = try #require(try call([["jsonrpc": "2.0", "id": 3, "method": "ping"]]))
    #expect((batch["error"] as? [String: Any])?["code"] as? Int == -32600)

    // 道具はすべて読み取りだけと宣言する。
    let list = try #require(try call(["jsonrpc": "2.0", "id": 4, "method": "tools/list"]))
    let tools = try #require((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
    #expect(tools.allSatisfy { ($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool == true })
  }

  @Test func fcpxmlReferencesKnownSourceFilesAndExportFormatsNameFiles() throws {
    let (recipe, src1, src2) = makeSampleRecipe(title: "My/MV:1")
    let sources = [
      src1: TimelineSourceMedia(fileURL: URL(fileURLWithPath: "/Volumes/Media/cam A & 1.mp4"), durationSeconds: 120)
    ]
    let fcpxml = TimelineExportFormat.fcpxml.export(recipe: recipe, sources: sources)
    let doc = try XMLDocument(xmlString: fcpxml, options: [])
    let reps = try doc.nodes(forXPath: "//asset/media-rep")
    #expect(reps.count == 1)
    let src = try #require((reps.first as? XMLElement)?.attribute(forName: "src")?.stringValue)
    #expect(src == URL(fileURLWithPath: "/Volumes/Media/cam A & 1.mp4").absoluteString)
    // 長さが分かっている素材は，その長さを asset に使う（120 秒 × 30fps）。
    let firstAsset = try #require(try doc.nodes(forXPath: "//asset").first as? XMLElement)
    #expect(firstAsset.attribute(forName: "duration")?.stringValue == "3600/30s")
    // 実体が分からない素材は，名前だけの asset になる。
    let assets = try doc.nodes(forXPath: "//asset").compactMap { $0 as? XMLElement }
    #expect(assets.count == 2)
    #expect(assets[1].elements(forName: "media-rep").isEmpty)
    _ = src2

    #expect(TimelineExportFormat.fcpxml.suggestedFileName(for: recipe) == "My_MV_1.fcpxml")
    #expect(TimelineExportFormat.edl.suggestedFileName(for: recipe) == "My_MV_1.edl")
    #expect(TimelineExportFormat.edl.export(recipe: recipe).hasPrefix("TITLE: My/MV:1"))
  }

  @Test func timelineSourcesSkipTrashedAndMissingVideos() {
    let (recipe, src1, src2) = makeSampleRecipe()
    let present = VideoItem(id: src1, originalFilename: "a.mp4", internalFilename: "a.mp4", duration: 30,
                            importDate: Date(timeIntervalSince1970: 0), creationDate: nil, fileHash: "a")
    let trashed = VideoItem(id: src2, originalFilename: "b.mp4", internalFilename: "b.mp4", duration: 40,
                            importDate: Date(timeIntervalSince1970: 0), creationDate: nil, fileHash: "b", isInTrash: true)
    let unrelated = VideoItem(id: UUID(), originalFilename: "c.mp4", internalFilename: "c.mp4", duration: 50,
                              importDate: Date(timeIntervalSince1970: 0), creationDate: nil, fileHash: "c")
    let sources = MediaLineageSources.timelineSources(
      for: recipe,
      videos: [present, trashed, unrelated],
      fileURL: { URL(fileURLWithPath: "/media/\($0.originalFilename)") }
    )
    #expect(sources == [src1: TimelineSourceMedia(fileURL: URL(fileURLWithPath: "/media/a.mp4"), durationSeconds: 30)])

    // 実ファイルが見つからない元動画も含めない。
    let none = MediaLineageSources.timelineSources(for: recipe, videos: [present], fileURL: { _ in nil })
    #expect(none.isEmpty)
  }

  @Test @MainActor
  func deletingMediaCompletelyRemovesItsLineageButKeepsDerivedRecords() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("LineageDeleteTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))

    let (recipe, src1, _) = makeSampleRecipe()
    let source = VideoItem(id: src1, originalFilename: "src.mp4", internalFilename: "src.mp4", duration: 30,
                           importDate: Date(timeIntervalSince1970: 0), creationDate: nil, fileHash: "s")
    let output = VideoItem(id: UUID(), originalFilename: "mv.mp4", internalFilename: "mv.mp4", duration: 6.5,
                           importDate: Date(timeIntervalSince1970: 0), creationDate: nil, fileHash: "m")
    library.videos = [source, output]
    library.lineageStore.upsert(MediaLineageRecord(outputVideoID: output.id, outputFilename: "mv.mp4", recipe: recipe))
    #expect(library.lineageStore.snapshotRecords.value.count == 1)

    // 元動画を消しても，派生メディアの記録（元のファイル名と区間）は残る。
    library.deleteVideos(videoIDs: [source.id])
    #expect(library.lineageStore.record(forOutputVideoID: output.id) != nil)

    // 派生メディア自身を消すと，その記録も消える。
    library.deleteVideos(videoIDs: [output.id])
    #expect(library.lineageStore.records.isEmpty)
    #expect(library.lineageStore.snapshotRecords.value.isEmpty)
  }
}
