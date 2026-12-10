import Foundation

/// ローカル AI エージェント向けにライブラリ検索・系譜参照・FCPXML/EDL 書き出しを提供する
/// JSON-RPC 2.0 ベースの MCP (Model Context Protocol) エンジン（#137）。
nonisolated struct LocalMCPServer: Sendable {
  let librarySnapshot: @Sendable () -> LibrarySnapshotData
  let lineageSnapshot: @Sendable () -> [MediaLineageRecord]

  init(
    librarySnapshot: @escaping @Sendable () -> LibrarySnapshotData,
    lineageSnapshot: @escaping @Sendable () -> [MediaLineageRecord] = { [] }
  ) {
    self.librarySnapshot = librarySnapshot
    self.lineageSnapshot = lineageSnapshot
  }

  func handleJSON(_ data: Data) -> Data {
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      return encodeError(id: nil, code: -32700, message: "Parse error")
    }
    let requestID = object["id"]
    guard let method = object["method"] as? String else {
      return encodeError(id: requestID, code: -32600, message: "Invalid Request")
    }
    let params = object["params"] as? [String: Any] ?? [:]

    switch method {
    case "initialize":
      return encodeResult(id: requestID, result: [
        "protocolVersion": "2024-11-05",
        "serverInfo": [
          "name": "ArkServer",
          "version": "1.0"
        ],
        "capabilities": [
          "tools": [:],
          "resources": [:]
        ]
      ])

    case "ping":
      return encodeResult(id: requestID, result: [:])

    case "tools/list":
      return encodeResult(id: requestID, result: [
        "tools": Self.toolDefinitions
      ])

    case "tools/call":
      return handleToolCall(id: requestID, params: params)

    case "resources/list":
      return encodeResult(id: requestID, result: [
        "resources": [
          [
            "uri": "arkserver://library/summary",
            "name": "Library Summary",
            "mimeType": "application/json"
          ],
          [
            "uri": "arkserver://lineage/records",
            "name": "Media Lineage Records",
            "mimeType": "application/json"
          ]
        ]
      ])

    case "resources/read":
      return handleResourceRead(id: requestID, params: params)

    default:
      return encodeError(id: requestID, code: -32601, message: "Method not found: \(method)")
    }
  }

  // MARK: - Tools

  private func handleToolCall(id: Any?, params: [String: Any]) -> Data {
    guard let name = params["name"] as? String else {
      return encodeError(id: id, code: -32602, message: "Missing tool name")
    }
    let args = params["arguments"] as? [String: Any] ?? [:]

    switch name {
    case "search_library":
      let query = (args["query"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let limit = min(max(1, args["limit"] as? Int ?? 50), 200)
      let snapshot = librarySnapshot()
      let matches = snapshot.videos.filter { item in
        guard !item.isInTrash else { return false }
        return query.isEmpty || item.originalFilename.localizedStandardContains(query)
      }.prefix(limit).map { item -> [String: Any] in
        [
          "id": item.id.uuidString,
          "filename": item.originalFilename,
          "duration": item.duration,
          "mediaType": item.mediaType.rawValue
        ]
      }
      return encodeToolText(id: id, jsonObject: ["items": Array(matches), "count": matches.count])

    case "list_albums":
      let snapshot = librarySnapshot()
      let albums = snapshot.albums.map { album -> [String: Any] in
        [
          "id": album.id.uuidString,
          "name": album.name,
          "type": album.type.rawValue,
          "count": album.videoIDs.count
        ]
      }
      return encodeToolText(id: id, jsonObject: ["albums": albums])

    case "get_media_lineage":
      guard let rawID = args["videoID"] as? String, let videoID = UUID(uuidString: rawID) else {
        return encodeError(id: id, code: -32602, message: "Invalid or missing videoID")
      }
      let records = lineageSnapshot()
      let ancestors = MediaLineageStore.ancestorVideoIDs(of: videoID, in: records).map(\.uuidString)
      let record = records.first { $0.outputVideoID == videoID }
      var payload: [String: Any] = [
        "videoID": videoID.uuidString,
        "ancestorVideoIDs": ancestors
      ]
      if let record {
        payload["outputFilename"] = record.outputFilename
        payload["kind"] = record.recipe.kind.rawValue
        payload["segmentCount"] = record.recipe.segments.count
      }
      return encodeToolText(id: id, jsonObject: payload)

    case "export_timeline":
      guard let rawID = args["outputVideoID"] as? String,
            let outputID = UUID(uuidString: rawID),
            let format = (args["format"] as? String)?.lowercased(),
            format == "fcpxml" || format == "edl" else {
        return encodeError(id: id, code: -32602, message: "Invalid outputVideoID or format (expected 'fcpxml' or 'edl')")
      }
      guard let record = lineageSnapshot().first(where: { $0.outputVideoID == outputID }) else {
        return encodeError(id: id, code: -32602, message: "Lineage record not found for outputVideoID")
      }
      let exported = format == "fcpxml"
        ? TimelineExporter.exportFCPXML(recipe: record.recipe)
        : TimelineExporter.exportEDL(recipe: record.recipe)
      return encodeResult(id: id, result: [
        "content": [
          [
            "type": "text",
            "text": exported
          ]
        ]
      ])

    default:
      return encodeError(id: id, code: -32601, message: "Unknown tool: \(name)")
    }
  }

  // MARK: - Resources

  private func handleResourceRead(id: Any?, params: [String: Any]) -> Data {
    guard let uri = params["uri"] as? String else {
      return encodeError(id: id, code: -32602, message: "Missing resource uri")
    }
    switch uri {
    case "arkserver://library/summary":
      let snapshot = librarySnapshot()
      let activeCount = snapshot.videos.filter { !$0.isInTrash }.count
      let payload: [String: Any] = [
        "totalVideos": activeCount,
        "trashedVideos": snapshot.videos.count - activeCount,
        "albumCount": snapshot.albums.count
      ]
      let text = Self.stringifyJSON(payload)
      return encodeResult(id: id, result: [
        "contents": [
          ["uri": uri, "mimeType": "application/json", "text": text]
        ]
      ])

    case "arkserver://lineage/records":
      let records = lineageSnapshot()
      let items = records.map { r -> [String: Any] in
        [
          "outputVideoID": r.outputVideoID.uuidString,
          "outputFilename": r.outputFilename,
          "kind": r.recipe.kind.rawValue,
          "parentVideoIDs": r.parentVideoIDs.map(\.uuidString)
        ]
      }
      let text = Self.stringifyJSON(["records": items])
      return encodeResult(id: id, result: [
        "contents": [
          ["uri": uri, "mimeType": "application/json", "text": text]
        ]
      ])

    default:
      return encodeError(id: id, code: -32602, message: "Unknown resource URI: \(uri)")
    }
  }

  // MARK: - JSON-RPC Encoding Helpers

  private static let toolDefinitions: [[String: Any]] = [
    [
      "name": "search_library",
      "description": "Search non-trashed media items in the ArkServer library by filename.",
      "inputSchema": [
        "type": "object",
        "properties": [
          "query": ["type": "string"],
          "limit": ["type": "integer"]
        ]
      ]
    ],
    [
      "name": "list_albums",
      "description": "List all albums with their types and item counts.",
      "inputSchema": ["type": "object", "properties": [:]]
    ],
    [
      "name": "get_media_lineage",
      "description": "Retrieve the provenance recipe and ancestor source IDs of a derived video.",
      "inputSchema": [
        "type": "object",
        "properties": ["videoID": ["type": "string"]],
        "required": ["videoID"]
      ]
    ],
    [
      "name": "export_timeline",
      "description": "Export a stored media recipe to FCPXML v1.10 or CMX 3600 EDL.",
      "inputSchema": [
        "type": "object",
        "properties": [
          "outputVideoID": ["type": "string"],
          "format": ["type": "string", "enum": ["fcpxml", "edl"]]
        ],
        "required": ["outputVideoID", "format"]
      ]
    ]
  ]

  private func encodeToolText(id: Any?, jsonObject: [String: Any]) -> Data {
    encodeResult(id: id, result: [
      "content": [
        [
          "type": "text",
          "text": Self.stringifyJSON(jsonObject)
        ]
      ]
    ])
  }

  private func encodeResult(id: Any?, result: Any) -> Data {
    var envelope: [String: Any] = [
      "jsonrpc": "2.0",
      "result": result
    ]
    envelope["id"] = id ?? NSNull()
    return (try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])) ?? Data()
  }

  private func encodeError(id: Any?, code: Int, message: String) -> Data {
    let envelope: [String: Any] = [
      "jsonrpc": "2.0",
      "id": id ?? NSNull(),
      "error": [
        "code": code,
        "message": message
      ]
    ]
    return (try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys])) ?? Data()
  }

  private static func stringifyJSON(_ object: Any) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else {
      return "{}"
    }
    return String(decoding: data, as: UTF8.self)
  }
}
