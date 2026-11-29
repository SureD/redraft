import Combine
import Foundation
import RedraftCore

enum LibrarySaveStatus: Equatable {
  case empty, saving, saved
  case failed(String)
}

/// Owns the article collection, not copies of the sessions' writable current documents.
@MainActor
final class WorkspaceStore: ObservableObject {
  @Published private(set) var sessions: [ArticleSession] = []
  @Published private var orderedExamples: [LibraryArticle.Example] = []
  var librarySessions: [ArticleSession] { sessions.filter { isInLibrary($0) } }
  var examples: [RewriteExample] { orderedExamples.map(\.value) }
  /// Unlike objectWillChange, this signal always sees the committed collection/session values.
  let changes = PassthroughSubject<Void, Never>()
  private var observations: [UUID: UUID] = [:]
  private var finishingReview: UUID?

  private let library: MarkdownFolderLibrary?
  private var saved: [UUID: MarkdownFolderLibrary.Commit] = [:]
  private var dirty: Set<UUID> = []
  private var saveTask: Task<Void, Never>?
  private var saveFailures: [UUID: String] = [:]
  private var folderNotice: String?
  var persistenceNotice: String? { saveFailures.values.first ?? folderNotice }
  var libraryLocation: URL? { library?.location }

  /// Explicitly in-memory for previews, injected sources and tests.
  init() { library = nil }

  init(libraryAt url: URL) throws {
    let library = try MarkdownFolderLibrary(at: url)
    self.library = library
    try apply(library.load())
  }

  convenience init(seed: WorkspaceSeed) throws {
    self.init()
    var ids = Set<UUID>()
    for item in seed.articles {
      guard ids.insert(item.document.id).inserted else {
        throw WorkspaceStoreError.duplicateArticle
      }
      let session = try ArticleSession(
        document: item.document, versions: item.versions,
        review: item.review.map(ReviewState.ready) ?? .idle)
      attach(session)
      sessions.append(session)
    }
    orderedExamples = seed.examples.filter { ids.contains($0.articleID) }.enumerated().map {
      .init(position: $0.offset, value: $0.element)
    }
  }

  func session(for id: UUID?) -> ArticleSession? {
    sessions.first { $0.document.id == id }
  }

  func articleLocation(for id: UUID) -> URL? { saved[id]?.location }

  static func legacyLocation() throws -> URL { try LegacyLibraryReader.location() }

  func reloadFolder() throws {
    guard let library else { return }
    try flush()
    try apply(library.load(cached: cachedFiles))
  }

  @discardableResult
  func importLegacyLibrary(at url: URL) throws -> Int {
    guard let library else { return 0 }
    try flush()
    let articles = try LegacyLibraryReader(at: url).load()
    let imported: Int
    do {
      imported = try library.importLegacy(articles, cached: cachedFiles)
    } catch {
      try? reloadFolder()
      throw error
    }
    try reloadFolder()
    return imported
  }

  private var cachedFiles: [URL: MarkdownFolderLibrary.Commit] {
    Dictionary(uniqueKeysWithValues: saved.values.map { ($0.location, $0) })
  }

  private func apply(_ contents: MarkdownFolderLibrary.Contents) throws {
    var next: [UUID: MarkdownFolderLibrary.Commit] = [:]
    var examples: [LibraryArticle.Example] = []
    var exampleIDs: Set<UUID> = []
    let sessionsByID = Dictionary(uniqueKeysWithValues: sessions.map { ($0.document.id, $0) })
    let retained = sessions.filter {
      guard let old = saved[$0.document.id] else { return true }
      return contents.unreadable.contains(old.location)
    }
    let keptFiles = retained.compactMap { saved[$0.document.id] }
    let updated = try (contents.commits + keptFiles).map { commit in
      let article = commit.article
      let id = article.document.id
      guard next.updateValue(commit, forKey: id) == nil else {
        throw WorkspaceStoreError.duplicateArticle
      }
      for example in article.history.examples {
        guard exampleIDs.insert(example.value.id).inserted else {
          throw WorkspaceStoreError.duplicateExample
        }
        examples.append(example)
      }
      if let existing = sessionsByID[id], saved[id]?.article == article { return existing }
      return try article.makeSession()
    }
    let merged = retained.filter { saved[$0.document.id] == nil } + updated
    var nextObservations: [UUID: UUID] = [:]
    for session in merged {
      let id = session.document.id
      if sessionsByID[id] === session { nextObservations[id] = observations[id] }
    }
    for session in sessions {
      let id = session.document.id
      if nextObservations[id] == nil, let token = observations[id] {
        session.removeObserver(token)
        session.cancelReview()
      }
    }
    observations = nextObservations
    for session in merged where observations[session.document.id] == nil { attach(session) }
    let previousNotice = folderNotice
    folderNotice = contents.notice
    saved = next
    if merged.elementsEqual(sessions, by: { $0 === $1 }), previousNotice == folderNotice { return }
    sessions = merged
    orderedExamples = examples.sorted { lhs, rhs in
      lhs.position == rhs.position ? lhs.value.id < rhs.value.id : lhs.position < rhs.position
    }
    changes.send()
  }

  func saveStatus(for id: UUID) -> LibrarySaveStatus? {
    guard library != nil else { return nil }
    if let failure = saveFailures[id] { return .failed(failure) }
    if dirty.contains(id) { return .saving }
    return saved[id] == nil ? .empty : .saved
  }

  func insert(_ document: Article) throws {
    guard session(for: document.id) == nil else { throw WorkspaceStoreError.duplicateArticle }
    let session = try ArticleSession(document: document)
    attach(session)
    sessions.insert(session, at: 0)
    sessionChanged(session)
  }

  func delete(_ id: UUID) throws {
    guard let session = session(for: id) else { return }
    // A failed delete must leave both the last disk version and unsaved session available.
    if let commit = saved[id] { try library?.delete(commit) }
    saved.removeValue(forKey: id)
    dirty.remove(id)
    saveFailures.removeValue(forKey: id)
    if let token = observations.removeValue(forKey: id) { session.removeObserver(token) }
    session.cancelReview()
    sessions.removeAll { $0.document.id == id }
    orderedExamples.removeAll { $0.value.articleID == id }
    changes.send()
  }

  func finishReview(articleID: UUID, acceptRemaining: Bool) throws {
    guard let session = session(for: articleID) else { return }
    // The session notifies before it returns the examples. Publish and persist them together.
    finishingReview = articleID
    defer { finishingReview = nil }
    let last = orderedExamples.last?.position ?? -1
    guard last <= Int.max - session.review.changes.count else {
      throw WorkspaceStoreError.invalidExampleOrder
    }
    let additions = try session.finishReview(acceptRemaining: acceptRemaining)
    orderedExamples.append(
      contentsOf: additions.enumerated().map {
        .init(position: last + $0.offset + 1, value: $0.element)
      })
    sessionChanged(session)
  }

  private func attach(_ session: ArticleSession) {
    observations[session.document.id] = session.observe { [weak self, weak session] in
      guard let self, let session, finishingReview != session.document.id else { return }
      sessionChanged(session)
    }
  }

  private func sessionChanged(_ session: ArticleSession) {
    let id = session.document.id
    if library != nil, isInLibrary(session) {
      dirty.insert(id)
      // Throttle rather than debounce indefinitely: continuous typing still reaches disk.
      if saveTask == nil {
        saveTask = Task { [weak self] in
          do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
          try? self?.flush()
        }
      }
    }
    objectWillChange.send()
    changes.send()
  }

  private func isInLibrary(_ session: ArticleSession) -> Bool {
    let id = session.document.id
    return saved[id] != nil || dirty.contains(id) || !isBlankPaper(session)
  }

  private func isBlankPaper(_ session: ArticleSession) -> Bool {
    let document = session.document
    return document.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && document.blocks.count == 1
      && document.blocks[0] == DocumentBlock(id: document.blocks[0].id)
      && document.marks.isEmpty && session.versions.isEmpty && session.rounds.isEmpty
      && !session.review.isReady
  }

  /// Synchronous lifecycle barrier. A failed article stays dirty for retry, other articles
  /// still save, and every failure remains visible until that article saves or is deleted.
  func flush() throws {
    saveTask?.cancel()
    saveTask = nil
    guard let library, !dirty.isEmpty else { return }
    var firstError: (any Error)?
    for session in sessions.reversed() where dirty.contains(session.document.id) {
      let id = session.document.id
      let pending: ReviewBatch? = if case .ready(let batch) = session.review { batch } else { nil }
      let article = LibraryArticle(
        document: session.document, pending: pending,
        history: .init(
          versions: session.versions, rounds: session.rounds,
          examples: orderedExamples.filter { $0.value.articleID == id }))
      do {
        if saved[id]?.article != article {
          saved[id] = try library.save(article, replacing: saved[id])
        }
        dirty.remove(id)
        saveFailures.removeValue(forKey: id)
      } catch {
        let title = session.document.title.isEmpty ? "未命名文章" : session.document.title
        saveFailures[id] = "「\(title)」尚未保存到本机：\(error.localizedDescription)"
        firstError = firstError ?? error
      }
    }
    objectWillChange.send()
    changes.send()
    if let firstError { throw firstError }
  }
}

enum WorkspaceStoreError: Error { case duplicateArticle, duplicateExample, invalidExampleOrder }
