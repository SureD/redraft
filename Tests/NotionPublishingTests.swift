import Foundation
import RedraftCore

@main
struct NotionPublishingTests {
  @MainActor
  static func main() async throws {
    try await createsDocumentWithImageAndTable()
    try await resumesQueueAndDeduplicates()
    try await respectsServerDelay()
    try await resumesLargePageAtLastConfirmedBatch()
    try await keepsUncertainCreatesForInspection()
    try await stopsWhenImageExceedsWorkspaceLimit()
    try await doesNotRedirectQueuedDrafts()
    print("Notion publishing: 7 scenarios passed (mock HTTP, no workspace writes)")
  }

  private static let parent = UUID(uuidString: "fba14f1a-0d89-4e7d-95ab-aefdd65186b3")!
  private static let page = UUID(uuidString: "dbfcfa9d-ac44-4af3-a240-4672e3590271")!
  private static let upload = UUID(uuidString: "7b4dde67-fec1-412f-a257-de8e9480002d")!
  private static let table = UUID(uuidString: "bf7b05fe-3624-4073-960a-114b61cccb90")!
  private static let token = "integration-secret"

  @MainActor
  private static func createsDocumentWithImageAndTable() async throws {
    let folder = try tempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gateway = Gateway()
    let secrets = Secrets()
    let queue = try NotionPublishingQueue(folder: folder, transport: gateway, credentials: secrets)
    let slug = parent.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    try await queue.configure(parent: "https://www.notion.so/成稿-\(slug)?pvs=4", token: token)
    try expect(
      queue.destination?.pageID == parent, "Validate and retain the authorized Notion page")
    try expect(
      NotionDestination.id(from: "https://notion.so.evil.invalid/" + slug) == nil
        && NotionDestination.id(from: "http://www.notion.so/" + slug) == nil,
      "Reject non-Notion or insecure links")
    let image = DocumentBlock(image: ImageContent(data: png, caption: "手稿图注"))
    let grid = DocumentBlock(table: TableContent(rows: [["正文", "状态"], ["第一稿", "完成"]]))
    let rendered = try BlockNoteDocument.encode([
      DocumentBlock(text: .init(string: "样稿")), image, grid,
    ])
    var tree = try JSONSerialization.jsonObject(with: rendered) as! [[String: Any]]
    tree[0]["content"] = [
      [
        "type": "link", "href": "https://example.org",
        "content": [
          ["type": "text", "text": "带链接", "styles": ["bold": true]]
        ],
      ]
    ]
    let formatted = try BlockNoteDocument.decode(
      JSONSerialization.data(withJSONObject: tree), previous: [], imageData: { _ in png })
    let draft = Article(title: "单篇稿件", blocks: formatted)
    try queue.enqueue(draft)
    try queue.enqueue(draft)
    queue.start()
    defer { queue.stop() }
    try await until("A document with images and table rows was not published") {
      queue.status(for: draft)
        == .published(URL(string: "https://www.notion.so/dbfcfa9dac444af3a2404672e3590271")!)
    }

    let calls = await gateway.calls
    try expect(
      calls.filter { $0.path == "/v1/pages" && $0.method == "POST" }.count == 1,
      "One page per revision despite repeated queue actions")
    guard let create = calls.first(where: { $0.path == "/v1/pages" && $0.method == "POST" }),
      let sentFile = calls.first(where: { $0.path.hasSuffix("/send") }),
      let root = calls.first(where: { $0.path.contains(page.uuidString.lowercased() + "/children") }
      ),
      let row = calls.first(where: { $0.path.contains(table.uuidString.lowercased() + "/children") }
      )
    else { throw Failure("Missing one of the required API operations") }
    try expect(
      create.object["parent"] as? [String: String] == [
        "type": "page_id", "page_id": parent.uuidString.lowercased(),
      ], "Create the new page only underneath the authorized page")
    try expect(
      sentFile.type?.hasPrefix("multipart/form-data; boundary=") == true
        && sentFile.data?.range(of: png) != nil
        && sentFile.data?.range(of: Data("name=\"file\"".utf8)) != nil,
      "Send the actual binary image as a multipart file upload")
    let blocks = root.object["children"] as? [[String: Any]] ?? []
    try expect(
      blocks.compactMap { $0["type"] as? String } == ["paragraph", "image", "table"],
      "Keep the manuscript order on the new Notion page")
    let caption = try JSONSerialization.data(withJSONObject: blocks[1])
    let richText = try JSONSerialization.data(withJSONObject: blocks[0])
    let firstRow = try JSONSerialization.data(withJSONObject: blocks[2])
    try expect(
      caption.range(of: Data("手稿图注".utf8)) != nil
        && caption.range(of: Data(upload.uuidString.lowercased().utf8)) != nil,
      "Attach the uploaded image at its original position with its caption")
    try expect(
      richText.range(of: Data("bold".utf8)) != nil
        && richText.range(of: Data("example.org".utf8)) != nil,
      "Preserve rich text and URL links")
    try expect(
      firstRow.range(of: Data("table_row".utf8)) != nil
        && row.data?.range(of: Data("第一稿".utf8)) != nil,
      "Create editable native tables and append every row")
    let directory = folder.appendingPathComponent(".redraft/notion")
    let archive = try Data(contentsOf: directory.appendingPathComponent("queue.json"))
    try expect(
      archive.range(of: Data(token.utf8)) == nil, "Keep credentials out of the work folder")
    try expect(
      try FileManager.default.contentsOfDirectory(atPath: directory.path).allSatisfy {
        !$0.hasSuffix(".article.json")
      }, "Only the publication receipt is retained after success")
  }

  @MainActor
  private static func resumesQueueAndDeduplicates() async throws {
    let folder = try tempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let secrets = Secrets()
    let gateway = Gateway(mode: .offlineOnce)
    let draft = Article(title: "离线待发", blocks: [DocumentBlock(text: .init(string: "原文"))])
    do {
      let first = try NotionPublishingQueue(
        folder: folder, transport: gateway, credentials: secrets)
      try await first.configure(parent: parent.uuidString, token: token)
      try first.enqueue(draft)
      try expect(first.status(for: draft) == .queued, "Persist pending work before sending")
    }
    do {
      let second = try NotionPublishingQueue(
        folder: folder, transport: gateway, credentials: secrets)
      second.start()
      try await until("A failed connection was not queued for retry") {
        if case .waiting = second.status(for: draft) { true } else { false }
      }
      second.stop()
    }
    do {
      let resumed = try NotionPublishingQueue(
        folder: folder, transport: gateway, credentials: secrets)
      defer { resumed.stop() }
      try expect(resumed.destination?.pageID == parent, "Restore configuration after reopen")
      resumed.start()
      resumed.retryPending()
      try await until("Persisted offline draft was not sent when resumed") {
        if case .published = resumed.status(for: draft) { true } else { false }
      }
      try resumed.enqueue(draft)
    }
    let writes = await gateway.posts
    try expect(writes == 2, "One definite offline attempt and one successful create are expected")
  }

  @MainActor
  private static func respectsServerDelay() async throws {
    let folder = try tempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gateway = Gateway(mode: .throttled)
    let queue = try NotionPublishingQueue(
      folder: folder, transport: gateway, credentials: Secrets())
    let draft = Article(title: "超额请求", blocks: [DocumentBlock()])
    try await queue.configure(parent: parent.uuidString, token: token)
    try queue.enqueue(draft)
    queue.start()
    defer { queue.stop() }
    try await until("A Notion 429 did not postpone the job") {
      if case .waiting = queue.status(for: draft) { true } else { false }
    }
    queue.retryPending()
    try await Task.sleep(for: .milliseconds(120))
    let attempts = await gateway.posts
    try expect(attempts == 1, "Manual retry must respect the Notion Retry-After header")
    try await until("Notion continued to wait after the retry window expired") {
      if case .published = queue.status(for: draft) { true } else { false }
    }
  }

  @MainActor
  private static func resumesLargePageAtLastConfirmedBatch() async throws {
    let folder = try tempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gateway = Gateway(mode: .throttledAppend)
    let secrets = Secrets()
    let draft = Article(
      title: "长稿",
      blocks: (1...102).map { DocumentBlock(text: .init(string: "第 \($0) 段")) })
    do {
      let first = try NotionPublishingQueue(
        folder: folder, transport: gateway, credentials: secrets)
      try await first.configure(parent: parent.uuidString, token: token)
      try first.enqueue(draft)
      first.start()
      try await until("Expected the second document batch to wait for a retry") {
        if case .waiting = first.status(for: draft) { true } else { false }
      }
      first.stop()
    }
    let resumed = try NotionPublishingQueue(
      folder: folder, transport: gateway, credentials: secrets)
    defer { resumed.stop() }
    resumed.start()
    try await until("A partially sent page did not resume") {
      if case .published = resumed.status(for: draft) { true } else { false }
    }
    let writes = await gateway.posts
    let batches = await gateway.calls.filter { $0.method == "PATCH" }.map {
      ($0.object["children"] as? [[String: Any]])?.count
    }
    try expect(
      writes == 1 && batches == [100, 2, 2],
      "Resume the same page at the last confirmed offset without repeating already committed blocks"
    )
  }

  @MainActor
  private static func keepsUncertainCreatesForInspection() async throws {
    let folder = try tempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gateway = Gateway(mode: .uncertain)
    let secrets = Secrets()
    let draft = Article(title: "不确定", blocks: [DocumentBlock()])
    do {
      let first = try NotionPublishingQueue(
        folder: folder, transport: gateway, credentials: secrets)
      try await first.configure(parent: parent.uuidString, token: token)
      try first.enqueue(draft)
      first.start()
      try await until("An ambiguous creation must ask the author to inspect Notion") {
        if case .needsAttention(let text) = first.status(for: draft) {
          return text.contains("未能确认")
        }
        return false
      }
      first.stop()
    }
    let reopened = try NotionPublishingQueue(
      folder: folder, transport: gateway, credentials: secrets)
    try reopened.enqueue(draft)
    reopened.start()
    reopened.retryPending()
    defer { reopened.stop() }
    try await Task.sleep(for: .milliseconds(120))
    let attempts = await gateway.posts
    try expect(attempts == 1, "An ambiguous create must never be silently repeated on reopen")
  }

  @MainActor
  private static func stopsWhenImageExceedsWorkspaceLimit() async throws {
    let folder = try tempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gateway = Gateway(mode: .sizeLimit)
    let queue = try NotionPublishingQueue(
      folder: folder, transport: gateway, credentials: Secrets())
    let draft = Article(title: "过大图片", blocks: [DocumentBlock(image: ImageContent(data: png))])
    try await queue.configure(parent: parent.uuidString, token: token)
    try queue.enqueue(draft)
    queue.start()
    defer { queue.stop() }
    try await until("Oversized attachment was not reported") {
      if case .needsAttention(let text) = queue.status(for: draft) {
        text.contains("图片超出")
      } else {
        false
      }
    }
    let calls = await gateway.calls
    try expect(
      calls.allSatisfy { $0.method == "GET" },
      "Check the workspace size limit before creating a Notion page or uploading bytes")
  }

  @MainActor
  private static func doesNotRedirectQueuedDrafts() async throws {
    let folder = try tempFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gateway = Gateway()
    let queue = try NotionPublishingQueue(
      folder: folder, transport: gateway, credentials: Secrets())
    let draft = Article(title: "旧目标", blocks: [DocumentBlock()])
    try await queue.configure(parent: parent.uuidString, token: token)
    try queue.enqueue(draft)
    try await queue.configure(parent: UUID().uuidString, token: token)
    queue.start()
    defer { queue.stop() }
    try await Task.sleep(for: .milliseconds(120))
    let writes = await gateway.posts
    try expect(writes == 0, "Changing a target page never reroutes a queued manuscript")
    try await queue.configure(parent: parent.uuidString, token: nil)
    try await until("Returning to the original destination should resume the draft") {
      if case .published = queue.status(for: draft) { true } else { false }
    }
  }

  private static let png = Data(
    base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+npHkAAAAASUVORK5CYII="
  )!
  private struct Failure: Error {
    let message: String
    init(_ message: String) { self.message = message }
  }

  private static func tempFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
  }

  private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws
  {
    guard try condition() else { throw Failure(message) }
  }

  @MainActor
  private static func until(_ message: String, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(6))
    while !condition(), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(15))
    }
    try expect(condition(), message)
  }

  @MainActor
  private final class Secrets: NotionCredentialStoring {
    private var credentials: [UUID: String] = [:]
    func token(for pageID: UUID) throws -> String? { credentials[pageID] }
    func save(_ token: String, for pageID: UUID) throws { credentials[pageID] = token }
  }

  private actor Gateway: NotionTransport {
    enum Mode: Sendable {
      case normal, offlineOnce, throttled, throttledAppend, uncertain, sizeLimit
    }
    struct Call: Sendable {
      let path: String
      let method: String
      let data: Data?
      let type: String?
      var object: [String: Any] {
        data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
      }
    }

    private(set) var calls: [Call] = []
    private(set) var posts = 0
    private var appendCount = 0
    let mode: Mode
    init(mode: Mode = .normal) { self.mode = mode }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
      guard let url = request.url, url.host == "api.notion.com",
        request.value(forHTTPHeaderField: "Authorization") == "Bearer " + token
      else { throw Failure("Unexpected request or unauthorized host") }
      let call = Call(
        path: url.path, method: request.httpMethod ?? "", data: request.httpBody,
        type: request.value(forHTTPHeaderField: "Content-Type"))
      calls.append(call)

      if call.method == "GET", call.path.hasPrefix("/v1/pages/") {
        return try result(
          url,
          [
            "id": url.lastPathComponent, "object": "page",
            "url": "https://www.notion.so/" + url.lastPathComponent,
          ])
      }
      if call.method == "GET", call.path == "/v1/users/me" {
        return try result(
          url,
          [
            "bot": [
              "workspace_limits": [
                "max_file_upload_size_in_bytes": mode == .sizeLimit ? 1 : 5_242_880
              ]
            ]
          ])
      }
      if call.method == "POST", call.path == "/v1/file_uploads" {
        return try result(url, ["id": upload.uuidString, "status": "pending"])
      }
      if call.method == "POST", call.path.hasSuffix("/send") {
        return try result(url, ["id": upload.uuidString, "status": "uploaded"])
      }
      if call.method == "POST", call.path == "/v1/pages" {
        posts += 1
        switch mode {
        case .offlineOnce where posts == 1: throw URLError(.notConnectedToInternet)
        case .uncertain: throw URLError(.timedOut)
        case .throttled where posts == 1:
          return try result(
            url, ["code": "rate_limited"], status: 429, headers: ["Retry-After": "2"])
        default: break
        }
        return try result(
          url,
          [
            "id": page.uuidString, "object": "page", "url": "https://evil.invalid/",
            "parent": ["type": "page_id", "page_id": parent.uuidString],
          ])
      }
      if call.method == "PATCH", call.path.hasSuffix("/children") {
        appendCount += 1
        if mode == .throttledAppend, appendCount == 2 {
          return try result(
            url, ["code": "rate_limited"], status: 429, headers: ["Retry-After": "2"])
        }
        let children = call.object["children"] as? [[String: Any]] ?? []
        return try result(
          url,
          [
            "results": children.map {
              ["id": ($0["type"] as? String == "table" ? table : UUID()).uuidString]
            }
          ])
      }
      throw Failure("Unexpected Notion endpoint")
    }

    private func result(
      _ url: URL, _ object: [String: Any], status: Int = 200, headers: [String: String] = [:]
    ) throws
      -> (Data, HTTPURLResponse)
    {
      (
        try JSONSerialization.data(withJSONObject: object),
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
      )
    }
  }
}
