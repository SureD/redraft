import Foundation

struct AllusionReference: Encodable, Sendable {
  let title: String
  let extract: String
  let pageID: Int

  var source: AgentSource {
    AgentSource(title: title, url: URL(string: "https://zh.wikipedia.org/?curid=\(pageID)")!)
  }
}

struct AllusionSearch: Sendable {
  private struct SearchFailure: LocalizedError {
    var errorDescription: String? { "暂时无法读取中文维基百科的资料。" }
  }

  var session: URLSession = .shared

  func search(_ term: String) async throws -> [AllusionReference] {
    var url = URLComponents(string: "https://zh.wikipedia.org/w/api.php")!
    url.queryItems = [
      .init(name: "action", value: "query"), .init(name: "format", value: "json"),
      .init(name: "formatversion", value: "2"), .init(name: "generator", value: "search"),
      .init(name: "gsrsearch", value: term), .init(name: "gsrlimit", value: "4"),
      .init(name: "prop", value: "extracts"), .init(name: "exintro", value: "1"),
      .init(name: "explaintext", value: "1"), .init(name: "exchars", value: "1000"),
      .init(name: "exlimit", value: "4"),
    ]
    guard let endpoint = url.url else { throw SearchFailure() }
    var request = URLRequest(url: endpoint, timeoutInterval: 15)
    request.setValue("Redraft/0.1 (macOS writing assistant)", forHTTPHeaderField: "User-Agent")
    do {
      let (data, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
        throw SearchFailure()
      }
      struct Reply: Decodable {
        struct Query: Decodable {
          struct Page: Decodable {
            let pageid: Int
            let title: String
            let index: Int
            let extract: String?
          }
          let pages: [Page]
        }
        let batchcomplete: Bool?
        let query: Query?
      }
      let reply = try JSONDecoder().decode(Reply.self, from: data)
      guard let pages = reply.query?.pages else {
        if reply.batchcomplete == true { return [] }
        throw SearchFailure()
      }
      return pages.sorted { $0.index < $1.index }.compactMap { page in
        guard let extract = page.extract, !extract.isEmpty, page.pageid > 0 else { return nil }
        return AllusionReference(title: page.title, extract: extract, pageID: page.pageid)
      }
    } catch {
      try Task.checkCancellation()
      throw SearchFailure()
    }
  }
}
