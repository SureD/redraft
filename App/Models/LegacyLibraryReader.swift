import Foundation
import RedraftCore
import SQLite3

/// This reader only opens pre-Markdown Redraft databases. All new writes go to ordinary files.
final class LegacyLibraryReader {
  private struct Header: Decodable {
    var metadata: Article
    var blockIDs: [UUID]
    var pending: ReviewBatch?
  }

  static func location() throws -> URL {
    if let path = ProcessInfo.processInfo.environment["REDRAFT_LIBRARY_PATH"] {
      guard path.hasPrefix("/") else { throw LegacyError("REDRAFT_LIBRARY_PATH 必须是绝对文件路径。") }
      return URL(fileURLWithPath: path)
    }
    return try FileManager.default.url(
      for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
    ).appendingPathComponent("Redraft", isDirectory: true).appendingPathComponent("Library.sqlite3")
  }

  private let db: OpaquePointer
  private let decoder = JSONDecoder()

  init(at url: URL) throws {
    var connection: OpaquePointer?
    guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
      let connection
    else {
      let message = String(cString: sqlite3_errmsg(connection))
      sqlite3_close(connection)
      throw LegacyError(message)
    }
    db = connection
    sqlite3_busy_timeout(db, 150)
    guard try integer("PRAGMA application_id") == 0x5244_4654,
      try integer("PRAGMA user_version") == 1
    else { throw LegacyError("无法识别旧版稿库。") }
  }

  deinit { sqlite3_close(db) }

  func load() throws -> [LibraryArticle] {
    try query("BEGIN")
    defer { try? query("ROLLBACK") }
    try query("PRAGMA foreign_key_check") { _ in throw LegacyError.invalidArchive }
    var blocks: [UUID: [UUID: DocumentBlock]] = [:]
    try query("SELECT article_id, id, payload FROM blocks") { row in
      let articleID = try uuid(row, 0)
      let block = try decoder.decode(DocumentBlock.self, from: blob(row, 2))
      guard try uuid(row, 1) == block.id,
        blocks[articleID, default: [:]].updateValue(block, forKey: block.id) == nil
      else { throw LegacyError.invalidArchive }
    }
    var articles: [LibraryArticle] = []
    var examples: Set<UUID> = []
    try query(
      """
      SELECT a.id, a.header, h.payload FROM articles AS a
      LEFT JOIN history AS h ON h.article_id = a.id ORDER BY a.rowid DESC
      """
    ) { row in
      let id = try uuid(row, 0)
      let header = try decoder.decode(Header.self, from: blob(row, 1))
      var document = header.metadata
      var parts = blocks.removeValue(forKey: id) ?? [:]
      guard document.id == id, document.blocks.isEmpty else { throw LegacyError.invalidArchive }
      document.blocks = try header.blockIDs.map {
        guard let block = parts.removeValue(forKey: $0) else { throw LegacyError.invalidArchive }
        return block
      }
      guard parts.isEmpty else { throw LegacyError.invalidArchive }
      let history = try decoder.decode(LibraryArticle.History.self, from: blob(row, 2))
      guard
        history.examples.allSatisfy({
          $0.position >= 0 && $0.value.articleID == id && examples.insert($0.value.id).inserted
        })
      else { throw LegacyError.invalidArchive }
      _ = try ArticleSession.validatedRestoration(
        document: document, versions: history.versions, rounds: history.rounds,
        review: header.pending.map(ReviewState.ready) ?? .idle)
      articles.append(LibraryArticle(document: document, pending: header.pending, history: history))
    }
    guard blocks.isEmpty else { throw LegacyError.invalidArchive }
    try query("COMMIT")
    return articles
  }

  private func query(_ sql: String, row: (OpaquePointer) throws -> Void = { _ in }) throws {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
      throw LegacyError(String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(statement) }
    while true {
      switch sqlite3_step(statement) {
      case SQLITE_ROW: try row(statement)
      case SQLITE_DONE: return
      default: throw LegacyError(String(cString: sqlite3_errmsg(db)))
      }
    }
  }

  private func integer(_ sql: String) throws -> Int64 {
    var result: Int64?
    try query(sql) { result = sqlite3_column_int64($0, 0) }
    guard let result else { throw LegacyError.invalidArchive }
    return result
  }

  private func uuid(_ row: OpaquePointer, _ column: Int32) throws -> UUID {
    guard let text = sqlite3_column_text(row, column),
      let id = UUID(uuidString: String(cString: text))
    else { throw LegacyError.invalidArchive }
    return id
  }

  private func blob(_ row: OpaquePointer, _ column: Int32) throws -> Data {
    guard sqlite3_column_type(row, column) == SQLITE_BLOB,
      let bytes = sqlite3_column_blob(row, column)
    else { throw LegacyError.invalidArchive }
    return Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, column)))
  }
}

private struct LegacyError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
  static let invalidArchive = Self("旧版稿库中的记录不完整或已损坏。")
}
