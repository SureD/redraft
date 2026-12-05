import Foundation
import RedraftCore

struct ManuscriptRevisionPreview: Identifiable, Equatable {
  let id: UUID
  let article: Article
  let sourceArticleID: UUID
  let sourceRevisionID: UUID
  let summary: String
  let corrections: [ManuscriptCorrection]
}

/// One completed pass per manuscript. The source, formatting and attachments stay in the
/// manuscript library. Rebuild the proposed copy only against the exact source revision.
struct ManuscriptRevisionRecord: Codable {
  let id: UUID
  let sourceArticleID: UUID
  let sourceRevisionID: UUID
  let candidateRevisionID: UUID?
  let proposedAt: Date?
  let revision: ManuscriptRevision
  let backend: String
  let instructionsDigest: String
  let sessionID: String

  func preview(for source: Article) throws -> ManuscriptRevisionPreview? {
    guard source.id == sourceArticleID, source.revisionID == sourceRevisionID else { return nil }
    var article = try revision.revisedArticle(from: source, id: id)
    article.revisionID = candidateRevisionID ?? id
    article.updatedAt = proposedAt ?? source.updatedAt
    return .init(
      id: id, article: article, sourceArticleID: sourceArticleID,
      sourceRevisionID: sourceRevisionID, summary: revision.summary,
      corrections: revision.corrections)
  }
}

extension WritingConversationStore {
  func revisionFile(articleID: UUID, profileID: UUID) throws -> URL {
    let file = try root(for: profileID).appendingPathComponent(
      "revisions/\(articleID.uuidString).json")
    guard file.path == file.resolvingSymlinksInPath().path else {
      throw CocoaError(.fileReadNoPermission)
    }
    return file
  }

  func loadRevision(articleID: UUID, profileID: UUID) throws -> ManuscriptRevisionRecord? {
    let file = try revisionFile(articleID: articleID, profileID: profileID)
    do {
      let record = try JSONDecoder().decode(
        ManuscriptRevisionRecord.self, from: Data(contentsOf: file))
      guard articleID == record.sourceArticleID else { throw CocoaError(.fileReadCorruptFile) }
      return record
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    }
  }

  func saveRevision(_ record: ManuscriptRevisionRecord, profileID: UUID) throws {
    let file = try revisionFile(articleID: record.sourceArticleID, profileID: profileID)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(record).write(to: file, options: .atomic)
  }
}
