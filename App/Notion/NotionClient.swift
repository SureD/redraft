import Foundation

struct NotionDestination: Codable, Equatable, Sendable {
  let pageID: UUID
  let pageURL: URL

  private enum CodingKeys: CodingKey { case pageID, pageURL }

  init(pageID: UUID, pageURL: URL) {
    self.pageID = pageID
    self.pageURL = Self.isNotionURL(pageURL) ? pageURL : Self.fallbackURL(for: pageID)
  }

  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      pageID: try values.decode(UUID.self, forKey: .pageID),
      pageURL: try values.decode(URL.self, forKey: .pageURL))
  }

  static func fallbackURL(for id: UUID) -> URL {
    let path = id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    return URL(string: "https://www.notion.so/" + path)!
  }

  static func id(from input: String) -> UUID? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if let id = parseID(text) { return id }
    guard let url = URL(string: text), isNotionURL(url) else { return nil }
    let component = url.lastPathComponent
    return parseID(component) ?? parseID(String(component.suffix(36)))
      ?? parseID(String(component.suffix(32)))
  }

  static func isNotionURL(_ url: URL) -> Bool {
    guard url.scheme == "https", url.user == nil, url.password == nil,
      url.port == nil || url.port == 443, let host = url.host
    else { return false }
    return ["notion.so", "notion.site", "notion.com"].contains {
      host == $0 || host.hasSuffix("." + $0)
    }
  }

  private static func parseID(_ raw: String) -> UUID? {
    if let id = UUID(uuidString: raw) { return id }
    guard raw.utf8.count == 32 else { return nil }
    let text = Array(raw)
    guard text.count == 32 else { return nil }
    return UUID(
      uuidString: [0..<8, 8..<12, 12..<16, 16..<20, 20..<32].map { String(text[$0]) }
        .joined(separator: "-"))
  }
}

protocol NotionTransport: Sendable {
  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct NotionHTTPS: NotionTransport {
  private final class Redirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask,
      willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }
  }

  private let session: URLSession

  init() {
    let settings = URLSessionConfiguration.ephemeral
    settings.timeoutIntervalForRequest = 30
    settings.timeoutIntervalForResource = 120
    settings.httpShouldSetCookies = false
    session = URLSession(configuration: settings, delegate: Redirects(), delegateQueue: nil)
  }

  func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response) = try await session.data(for: request)
    guard let response = response as? HTTPURLResponse else { throw NotionFailure.unknownWrite }
    return (data, response)
  }
}

enum NotionFailure: LocalizedError {
  case invalidPage, missingCredential, invalidCredential, unavailablePage, insufficientPermission
  case rejected, imageLimit, invalidImage, unsupportedContent, oversizedContent
  case offline
  case temporary(TimeInterval?)
  case unknownWrite, unconfirmedPage, unconfirmedContent
  case credentialStore, queueLocked, unusableQueue

  var errorDescription: String? {
    switch self {
    case .invalidPage: "请填入 Notion 页面链接或页面 ID。"
    case .missingCredential: "请先保存 Notion 连接密钥。"
    case .invalidCredential: "Notion 连接密钥无效，请重新连接。"
    case .unavailablePage: "无法访问该页面。请在 Notion 中把连接添加到选定的父页面。"
    case .insufficientPermission: "Notion 拒绝此次写入。请检查连接的新增内容权限或工作空间额度。"
    case .rejected: "Notion 拒绝了这篇稿件，请检查内容和目标页面。"
    case .imageLimit: "图片超出此 Notion 工作空间的单个文件大小限制。"
    case .invalidImage: "稿件里有尚未就绪或无法读取的图片，请检查本地附件。"
    case .unsupportedContent: "稿件包含当前无法转换到 Notion 的内容。"
    case .oversizedContent: "稿件里的单个内容块超出 Notion 大小限制。"
    case .offline: "暂时无法连接 Notion，恢复联网后会重试。"
    case .temporary: "Notion 暂时无法处理请求，稍后会重试。"
    case .unknownWrite: "未能确认 Notion 的写入结果。"
    case .unconfirmedPage: "未能确认 Notion 是否已创建页面。请在目标父页面核对，队列会保留这次提交以避免重复创建。"
    case .unconfirmedContent: "Notion 页面已创建，但未能确认最后一批正文是否写入。请从目标父页面打开稿件核对。"
    case .credentialStore: "无法访问 macOS 钥匙串中的 Notion 连接密钥。"
    case .queueLocked: "另一 Redraft 窗口正在使用这个文件夹的 Notion 队列。"
    case .unusableQueue: "无法读取或保存 Notion 队列。"
    }
  }

  var retryDelay: TimeInterval? {
    switch self {
    case .offline: 15
    case .temporary(let seconds): max(1, seconds ?? 5)
    default: nil
    }
  }
}

struct NotionClient: Sendable {
  struct Page: Decodable, Sendable {
    struct Parent: Decodable, Sendable {
      let pageID: UUID?
      private enum CodingKeys: String, CodingKey { case pageID = "page_id" }
    }
    let id: UUID
    let url: URL
    let object: String?
    let archived: Bool?
    let inTrash: Bool?
    let parent: Parent?

    private enum CodingKeys: String, CodingKey {
      case id, url, object, archived, parent
      case inTrash = "in_trash"
    }

    var destination: NotionDestination {
      NotionDestination(pageID: id, pageURL: url)
    }
  }

  let transport: any NotionTransport

  func page(_ id: UUID, token: String) async throws -> Page {
    let data = try await request("GET", "pages/\(id.uuidString.lowercased())", token: token)
    guard let result = try? JSONDecoder().decode(Page.self, from: data),
      result.id == id, result.object == "page", result.archived != true, result.inTrash != true
    else { throw NotionFailure.unavailablePage }
    return result
  }

  func fileSizeLimit(token: String) async throws -> Int? {
    struct User: Decodable {
      struct Bot: Decodable {
        struct Limits: Decodable {
          let maxFileUploadSizeInBytes: Int?
          private enum CodingKeys: String, CodingKey {
            case maxFileUploadSizeInBytes = "max_file_upload_size_in_bytes"
          }
        }
        let workspaceLimits: Limits?
        private enum CodingKeys: String, CodingKey { case workspaceLimits = "workspace_limits" }
      }
      let bot: Bot?
    }
    let data = try await request("GET", "users/me", token: token)
    guard let user = try? JSONDecoder().decode(User.self, from: data) else {
      throw NotionFailure.temporary(nil)
    }
    return user.bot?.workspaceLimits?.maxFileUploadSizeInBytes
  }

  func upload(_ attachment: NotionAttachment, token: String) async throws -> UUID {
    struct Upload: Decodable {
      let id: UUID
      let status: String
    }
    let result = try await request(
      "POST", "file_uploads", token: token,
      body: try JSONSerialization.data(withJSONObject: [
        "filename": attachment.filename, "content_type": attachment.mime,
      ]))
    guard let upload = try? JSONDecoder().decode(Upload.self, from: result) else {
      throw NotionFailure.temporary(nil)
    }
    let id = upload.id
    let boundary = UUID().uuidString
    var file = Data("--\(boundary)\r\n".utf8)
    file.append(
      Data(
        "Content-Disposition: form-data; name=\"file\"; filename=\"\(attachment.filename)\"\r\n"
          .utf8))
    file.append(Data("Content-Type: \(attachment.mime)\r\n\r\n".utf8))
    file.append(attachment.data)
    file.append(Data("\r\n--\(boundary)--\r\n".utf8))
    let sent = try await request(
      "POST", "file_uploads/\(id.uuidString.lowercased())/send", token: token, body: file,
      contentType: "multipart/form-data; boundary=\(boundary)")
    guard let response = try? JSONDecoder().decode(Upload.self, from: sent),
      response.id == id, response.status == "uploaded"
    else { throw NotionFailure.temporary(nil) }
    return id
  }

  func createPage(parent: UUID, token: String, body: Data) async throws -> Page {
    let data = try await request("POST", "pages", token: token, body: body, mutatesPage: true)
    guard let page = try? JSONDecoder().decode(Page.self, from: data), page.id != parent,
      page.object == "page", page.parent?.pageID == parent
    else { throw NotionFailure.unknownWrite }
    return page
  }

  func append(to parent: UUID, token: String, body: Data, count: Int) async throws -> [UUID] {
    struct Appended: Decodable {
      struct Block: Decodable { let id: UUID }
      let results: [Block]
    }
    let data = try await request(
      "PATCH", "blocks/\(parent.uuidString.lowercased())/children", token: token, body: body,
      mutatesPage: true)
    guard let result = try? JSONDecoder().decode(Appended.self, from: data),
      result.results.count == count, Set(result.results.map(\.id)).count == count
    else { throw NotionFailure.unknownWrite }
    return result.results.map(\.id)
  }

  private func request(
    _ method: String, _ path: String, token: String, body: Data? = nil,
    contentType: String = "application/json", mutatesPage: Bool = false
  ) async throws -> Data {
    try Task.checkCancellation()
    let url = URL(string: "https://api.notion.com/v1/" + path)!
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("2026-03-11", forHTTPHeaderField: "Notion-Version")
    if let body {
      request.httpBody = body
      request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    }
    let data: Data
    let response: HTTPURLResponse
    do {
      (data, response) = try await transport.data(for: request)
    } catch let error as URLError {
      switch error.code {
      case .notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
        .internationalRoamingOff, .dataNotAllowed:
        throw NotionFailure.offline
      default: throw mutatesPage ? NotionFailure.unknownWrite : NotionFailure.temporary(nil)
      }
    } catch {
      throw mutatesPage ? NotionFailure.unknownWrite : NotionFailure.temporary(nil)
    }

    switch response.statusCode {
    case 200..<300: return data
    case 401: throw NotionFailure.invalidCredential
    case 403: throw NotionFailure.insufficientPermission
    case 404: throw NotionFailure.unavailablePage
    case 429, 529:
      struct ServiceError: Decodable {
        struct Details: Decodable {
          let rateLimitReason: String?
          private enum CodingKeys: String, CodingKey { case rateLimitReason = "rate_limit_reason" }
        }
        let additionalData: Details?
        private enum CodingKeys: String, CodingKey { case additionalData = "additional_data" }
      }
      if (try? JSONDecoder().decode(ServiceError.self, from: data))?.additionalData?
        .rateLimitReason == "public_api_request_blocked"
      {
        throw NotionFailure.insufficientPermission
      }
      let seconds = response.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init)
      throw NotionFailure.temporary(seconds.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil })
    case 408, 500..<600:
      throw mutatesPage ? NotionFailure.unknownWrite : NotionFailure.temporary(nil)
    default: throw NotionFailure.rejected
    }
  }
}
