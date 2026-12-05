import Foundation

enum WritingExchangeState: Codable, Equatable {
  case running, completed
  case failed(String)
  case interrupted
}

struct WritingExchange: Codable, Equatable, Identifiable {
  var id = UUID()
  let request: String
  let selection: String?
  var reply: String?
  var artifacts: [WritingArtifact] = []
  var state: WritingExchangeState = .running
  var savedDrafts: [Int: UUID] = [:]
}

struct WritingConversation: Codable {
  var exchanges: [WritingExchange] = []
  var instructionsDigest: String?
  var backend: String?
  var sessionID: String?

  mutating func restoreExchanges() {
    for index in exchanges.indices {
      switch exchanges[index].state {
      case .running:
        exchanges[index].state = .interrupted
        sessionID = nil
      case .failed(let message):
        exchanges[index].state = .failed(DSHRuntimeError.updatedMessage(message))
      default:
        break
      }
    }
  }

  /// The local journal remains readable when native runtime history moves or the backend changes.
  var recoveryContext: String {
    let history = exchanges.filter { $0.state == .completed }.suffix(8).map { exchange in
      let details = exchange.artifacts.map { item in
        switch item {
        case .source(let source): return "\(source.title) \(source.url.absoluteString)"
        case .note(let note): return "\(note.quote) — \(note.message)"
        case .draft(let draft): return "\(draft.title)\n\(draft.markdown.prefix(700))"
        case .memory(let note): return "曾提议记住：\(note)"
        }
      }.joined(separator: "\n")
      return """
        作者：\(exchange.request.prefix(1200))
        引文：\((exchange.selection ?? "").prefix(600))
        助手：\((exchange.reply ?? "").prefix(1800))
        资料：\(details.prefix(1200))
        """
    }
    return String(history.joined(separator: "\n\n").suffix(12_000))
  }
}

struct WritingConversationStore {
  let directory: URL
  let isTemporary: Bool

  init(library: URL?) {
    isTemporary = library == nil
    directory =
      (library?.appendingPathComponent(".redraft/agent", isDirectory: true)
      ?? FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString, isDirectory: true))
      .standardizedFileURL
  }

  func root(for profile: UUID) throws -> URL {
    let base = directory.appendingPathComponent(profile.uuidString, isDirectory: true)
    guard base.path == base.resolvingSymlinksInPath().path else { throw unsafeLocation() }
    return base
  }

  private func file(_ thread: String, profile: UUID) throws -> URL {
    let url = try root(for: profile).appendingPathComponent(thread + ".json")
    guard url.path == url.resolvingSymlinksInPath().path else { throw unsafeLocation() }
    return url
  }

  func load(_ thread: String, profile: UUID) throws -> WritingConversation {
    let url = try file(thread, profile: profile)
    do {
      var result = try JSONDecoder().decode(WritingConversation.self, from: Data(contentsOf: url))
      result.restoreExchanges()
      return result
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return WritingConversation()
    }
  }

  func save(_ conversation: WritingConversation, thread: String, profile: UUID) throws {
    let url = try file(thread, profile: profile)
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(conversation).write(to: url, options: .atomic)
  }

  private func unsafeLocation() -> NSError {
    NSError(domain: "Redraft", code: 1, userInfo: [NSLocalizedDescriptionKey: "助手记录目录不能使用符号链接。"])
  }
}
