import Foundation
import RedraftCore

/// Only ready batches are durable. Running requests belong to the active session.
struct LibraryArticle: Codable, Equatable {
  struct Example: Codable, Equatable {
    let position: Int
    let value: RewriteExample
  }

  struct History: Codable, Equatable {
    var versions: [ArticleVersion] = []
    var rounds: [AnnotationRound] = []
    var examples: [Example] = []
  }

  var document: Article
  var pending: ReviewBatch? = nil
  var history = History()

  @MainActor func makeSession() throws -> ArticleSession {
    try ArticleSession(
      document: document, versions: history.versions, rounds: history.rounds,
      review: pending.map(ReviewState.ready) ?? .idle)
  }
}
