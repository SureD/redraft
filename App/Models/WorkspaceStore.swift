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
  static let ideaFolderName = MarkdownFolderLibrary.ideaFolderName

  @Published private(set) var sessions: [ArticleSession] = []
  @Published private var orderedExamples: [LibraryArticle.Example] = []
  var librarySessions: [ArticleSession] { sessions.filter { isInLibrary($0) } }
  var examples: [RewriteExample] { orderedExamples.map(\.value) }
  /// Unlike objectWillChange, this signal always sees the committed collection/session values.
  let changes = PassthroughSubject<Void, Never>()
  private var observations: [UUID: UUID] = [:]
  private var finishingReview: UUID?
  private var preparedIdeaIDs: Set<UUID> = []
  private var resolvedIdeaTitles: Set<UUID> = []

  private let library: MarkdownFolderLibrary?
  private var saved: [UUID: MarkdownFolderLibrary.Commit] = [:]
  private(set) var folders: [String] = []
  private var draftFolders: [UUID: String] = [:]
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

  func isInIdeaFolder(_ id: UUID) -> Bool {
    guard let library, let file = articleLocation(for: id) else { return false }
    return library.isInIdeaFolder(file)
  }

  func folderName(for id: UUID) -> String? {
    if let pending = draftFolders[id] { return pending }
    guard let library, let file = articleLocation(for: id) else { return nil }
    let parts = file.pathComponents.dropFirst(library.location.pathComponents.count)
    return parts.count > 1 ? parts.first : nil
  }

  func createFolder(named name: String) throws {
    guard let library else { return }
    try library.createFolder(named: name)
    folders.append(name)
    changes.send()
  }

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
    let foldersChanged = folders != contents.folders
    folders = contents.folders
    if merged.elementsEqual(sessions, by: { $0 === $1 }), previousNotice == folderNotice,
      !foldersChanged
    {
      return
    }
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

  func insert(_ document: Article, in folder: String? = nil) throws {
    guard session(for: document.id) == nil else { throw WorkspaceStoreError.duplicateArticle }
    let session = try ArticleSession(document: document)
    draftFolders[document.id] = folder
    attach(session)
    sessions.insert(session, at: 0)
    sessionChanged(session)
  }

  func prepareIdeaDraft(id: UUID, text: String, allowCreation: Bool) throws -> Bool {
    try reloadFolder()
    if let session = session(for: id) {
      if session.document.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !hasResolvedIdeaTitle(id),
        !session.review.isReady, !session.review.isRunning,
        let library, let commit = saved[id], !commit.hasInitialIdeaTitle
      {
        try library.fillInitialIdeaTitle(Self.ideaTitle(from: text), for: commit)
        try reloadFolder()
      }
      preparedIdeaIDs.insert(id)
      return true
    }
    guard allowCreation else { return false }
    try syncIdeaDraft(id: id, text: text)
    return true
  }

  func syncIdeaDraft(id: UUID, text: String) throws {
    if session(for: id) != nil {
      preparedIdeaIDs.insert(id)
      return
    }

    let blocks = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
      .map { DocumentBlock(text: .init(string: String($0))) }
    let document = Article(id: id, title: Self.ideaTitle(from: text), blocks: blocks)
    if let library {
      let commit = try library.insertDraftIfMissing(document, cached: cachedFiles)
      let draft = try commit.article.makeSession()
      let examples = orderedExamples + commit.article.history.examples
      guard Set(examples.map(\.value.id)).count == examples.count else {
        throw WorkspaceStoreError.duplicateExample
      }
      let index =
        sessions.firstIndex { $0.document.updatedAt < draft.document.updatedAt }
        ?? sessions.endIndex
      saved[id] = commit
      preparedIdeaIDs.insert(id)
      attach(draft)
      if !commit.article.history.examples.isEmpty {
        orderedExamples = examples.sorted { lhs, rhs in
          lhs.position == rhs.position ? lhs.value.id < rhs.value.id : lhs.position < rhs.position
        }
      }
      sessions.insert(draft, at: index)
      changes.send()
    } else {
      try insert(document)
      preparedIdeaIDs.insert(id)
    }
  }

  func canSuggestIdeaTitle(id: UUID, sourceText: String) -> Bool {
    guard isPreparedIdea(id), !hasResolvedIdeaTitle(id), let session = session(for: id),
      !session.review.isReady, !session.review.isRunning
    else { return false }
    let originalTitle = Self.ideaTitle(from: sourceText).utf8
    guard session.document.title.utf8.elementsEqual(originalTitle) else { return false }
    if library != nil {
      return saved[id]?.article.document.title.utf8.elementsEqual(originalTitle) == true
    }
    return true
  }

  func applySuggestedIdeaTitle(_ suggestion: String, id: UUID, sourceText: String) throws {
    let title = suggestion.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, !title.contains(where: \.isNewline),
      canSuggestIdeaTitle(id: id, sourceText: sourceText),
      let index = sessions.firstIndex(where: { $0.document.id == id })
    else { return }
    let current = sessions[index]
    var article = archive(current)
    let replacement: ArticleSession?
    if title.utf8.elementsEqual(current.document.title.utf8) {
      replacement = nil
    } else {
      let next = try article.makeSession()
      try next.updateDocument { $0.title = title }
      article.document = next.document
      replacement = next
    }

    if let library {
      guard let previous = saved[id] else { return }
      saved[id] = try library.save(article, replacing: previous, resolvesIdeaTitle: true)
      dirty.remove(id)
      saveFailures.removeValue(forKey: id)
    }
    resolvedIdeaTitles.insert(id)
    if let replacement {
      if let token = observations.removeValue(forKey: id) { current.removeObserver(token) }
      attach(replacement)
      sessions[index] = replacement
    }
    objectWillChange.send()
    changes.send()
  }

  func keepManualIdeaTitle(for id: UUID) {
    guard isPreparedIdea(id), !hasResolvedIdeaTitle(id), let session = session(for: id) else {
      return
    }
    resolvedIdeaTitles.insert(id)
    sessionChanged(session)
  }

  private func isPreparedIdea(_ id: UUID) -> Bool {
    preparedIdeaIDs.contains(id) || saved[id]?.hasInitialIdeaTitle == true
  }

  private func hasResolvedIdeaTitle(_ id: UUID) -> Bool {
    resolvedIdeaTitles.contains(id) || saved[id]?.hasResolvedIdeaTitle == true
  }

  private static func ideaTitle(from text: String) -> String {
    guard
      let line = text.split(whereSeparator: \.isNewline).lazy
        .map({ $0.trimmingCharacters(in: .whitespaces) }).first(where: { !$0.isEmpty })
    else { return "未命名灵感" }
    let sentenceEnd = line.indices.dropFirst().first { index in
      let mark = line[index]
      if "。！？!?；;".contains(mark) { return true }
      if mark != "." { return false }
      let after = line.index(after: index)
      return after == line.endIndex || line[after].isWhitespace
    }
    return line[..<(sentenceEnd ?? line.endIndex)].prefix(28).trimmingCharacters(in: .whitespaces)
  }

  func delete(_ id: UUID) throws {
    guard let session = session(for: id) else { return }
    // A failed delete must leave both the last disk version and unsaved session available.
    if let commit = saved[id] { try library?.delete(commit) }
    saved.removeValue(forKey: id)
    draftFolders.removeValue(forKey: id)
    preparedIdeaIDs.remove(id)
    resolvedIdeaTitles.remove(id)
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

  private func archive(_ session: ArticleSession) -> LibraryArticle {
    let pending: ReviewBatch? = if case .ready(let batch) = session.review { batch } else { nil }
    return LibraryArticle(
      document: session.document, pending: pending,
      history: .init(
        versions: session.versions, rounds: session.rounds,
        examples: orderedExamples.filter { $0.value.articleID == session.document.id }))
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
      let article = archive(session)
      let previous = saved[id]
      let resolvesIdeaTitle =
        resolvedIdeaTitles.contains(id) && previous?.hasResolvedIdeaTitle != true
      do {
        if previous?.article != article || resolvesIdeaTitle {
          saved[id] = try library.save(
            article, replacing: previous, resolvesIdeaTitle: resolvesIdeaTitle,
            folderName: draftFolders[id])
          draftFolders.removeValue(forKey: id)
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
