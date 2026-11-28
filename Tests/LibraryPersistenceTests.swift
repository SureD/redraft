import Foundation
import RedraftCore
import SQLite3

/// Standalone integration tests: every open creates a new SQLite connection; no production path
/// or demo seed is used. Faults are injected by a separate SQLite client, not a mock store.
@main
@MainActor
struct LibraryPersistenceTests {
  static func main() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await blankPaperAndAutosave(folder.appendingPathComponent("scratch.sqlite3"))
    try await archiveAndReview(folder.appendingPathComponent("review.sqlite3"))
    try incrementalAndAtomicWrites(folder.appendingPathComponent("faults.sqlite3"))
    try staleWriters(folder.appendingPathComponent("conflicts.sqlite3"))
    try unreadableLibraries(folder.appendingPathComponent("invalid.sqlite3"))
    try exportProtectsFiles(folder.appendingPathComponent("protected.sqlite3"))
    try exportWithWriteAheadLog(folder.appendingPathComponent("wal-source.sqlite3"))
    print("SQLite library: 8 scenarios passed")
  }

  private static func blankPaperAndAutosave(_ url: URL) async throws {
    for _ in 0..<3 {
      let launch = try WorkspaceStore(libraryAt: url)
      try expect(
        launch.sessions.isEmpty && launch.examples.isEmpty,
        "Blank launches must not accumulate drafts or examples")
      try launch.insert(Article(title: "", blocks: [DocumentBlock()]))
      try launch.flush()
    }
    let store = try WorkspaceStore(libraryAt: url)
    let paper = Article(title: "", blocks: [DocumentBlock()])
    try store.insert(paper)
    try expect(store.saveStatus(for: paper.id) == .empty, "An untouched sheet is not a saved draft")
    let session = try requireSession(paper.id, in: store)
    try session.updateDocument { $0.blocks[0].text.string = "正文里可找回的第一句话。" }
    try expect(store.saveStatus(for: paper.id) == .saving, "The first edit is waiting for disk")
    // Exercise the timer, not just the lifecycle barrier. No explicit title or save action.
    try await eventually("First edit was not autosaved") {
      try WorkspaceStore(libraryAt: url).session(for: paper.id)?.document == session.document
    }
    try expect(store.saveStatus(for: paper.id) == .saved, "Autosave publishes the durable state")
    let titled = Article(title: "", blocks: [DocumentBlock()])
    try store.insert(titled)
    let second = try requireSession(titled.id, in: store)
    try second.updateDocument { $0.title = "只有标题" }
    try store.flush()
    let restored = try WorkspaceStore(libraryAt: url)
    try expect(
      restored.sessions.map(\.document) == [second.document, session.document],
      "Keep titles, searchable bodies, IDs, timestamps and revisions")
    try session.updateDocument { $0.blocks[0].text = RichTextContent() }
    try store.flush()
    try expect(
      store.librarySessions.contains { $0.document.id == paper.id },
      "A previously saved draft remains in the library after its text is cleared")
    try expect(
      try requireSession(paper.id, in: WorkspaceStore(libraryAt: url)).document == session.document,
      "Clearing an existing draft is not deletion")
  }

  private static func archiveAndReview(_ url: URL) async throws {
    let root = UUID()
    let child = UUID()
    let nested = Data(
      """
      [{"id":"\(root)","type":"checkListItem","props":{"checked":true},
        "content":[{"type":"link","href":"https://example.org/","content":[{"type":"text","text":"起稿 👩🏽‍💻","styles":{"code":true}}]}],
        "children":[{"id":"\(child)","type":"quote","content":"子段"}]}]
      """.utf8)
    var blocks = try BlockNoteDocument.decode(nested, previous: []) { _ in nil }
    blocks.append(
      DocumentBlock(
        image: ImageContent(
          data: Data([0, 1, 127, 255]), caption: "插图", altText: "本机图片", width: 0.5)))
    blocks.append(DocumentBlock(table: TableContent(rows: [["地区", "温度"], ["$null", "20"]])))
    let article = Article(title: "混排稿", blocks: blocks, marks: [root: "更具体"])
    let store = try WorkspaceStore(libraryAt: url)
    try store.insert(article)
    let session = try requireSession(article.id, in: store)
    let version = session.saveVersion(title: "初稿")
    try session.beginReview(using: SuggestionFixture(block: root, delay: .seconds(60)))
    try store.flush()
    let cold = try requireSession(article.id, in: WorkspaceStore(libraryAt: url))
    try expect(
      cold.review == .idle && cold.document == session.document && cold.versions == [version],
      "Never resurrect an in-flight request or manufacture a revision")
    try expect(
      try BlockNoteDocument.encode(cold.document.blocks)
        == BlockNoteDocument.encode(session.document.blocks),
      "Nested types, editor metadata, cell IDs and inline marks survive SQLite")
    session.cancelReview()
    try session.beginReview(using: SuggestionFixture(block: root))
    try await eventually("Review fixture did not become ready") { session.review.isReady }
    let change = session.review.changes[0]
    try session.rewrite(changeID: change.id, text: "我的表达", reason: "保留作者的语气")
    try store.flush()
    let resumed = try WorkspaceStore(libraryAt: url)
    let editing = try requireSession(article.id, in: resumed)
    try expect(
      editing.document == session.document && editing.review == session.review,
      "Pending decisions, reason and suggestion IDs must remain editable")
    try resumed.finishReview(articleID: article.id, acceptRemaining: false)
    try resumed.flush()
    let next = try WorkspaceStore(libraryAt: url)
    let finished = try requireSession(article.id, in: next)
    try expect(
      finished.document == editing.document && finished.versions == [version]
        && finished.review == .idle,
      "Finishing a restored review preserves its actual resulting revision")
    try expect(
      finished.rounds == editing.rounds && finished.rounds.count == 1
        && next.examples == resumed.examples && next.examples.count == 1,
      "Round source, result, suggestions and examples must commit together")
    let later = Article(title: "第二份", blocks: [DocumentBlock(text: RichTextContent(string: "成稿"))])
    try next.insert(later)
    let second = try requireSession(later.id, in: next)
    try second.beginReview(using: SuggestionFixture(block: later.blocks[0].id))
    try await eventually("Second fixture did not finish") { second.review.isReady }
    try next.finishReview(articleID: later.id, acceptRemaining: true)
    try next.flush()
    try expect(
      try WorkspaceStore(libraryAt: url).examples == next.examples,
      "Preserve global example order, not article load order")
    try finished.beginReview(using: SuggestionFixture(block: root))
    try await eventually("Pending export fixture did not finish") { finished.review.isReady }
    try finished.rewrite(changeID: finished.review.changes[0].id, text: "待定文字", reason: "待定取舍")
    try next.flush()
    try exportRichLibrary(url, from: next, articleID: article.id)
    try finished.updateDocument { $0.title = "未立即落盘的改名" }
    try next.delete(article.id)
    try next.flush()
    let remaining = try WorkspaceStore(libraryAt: url)
    try expect(
      remaining.sessions.map(\.document) == [second.document] && remaining.examples.count == 1
        && remaining.examples.first?.articleID == later.id,
      "Deleting a dirty article removes just its blocks, history and examples without resurrection")
  }

  private static func exportRichLibrary(_ url: URL, from source: WorkspaceStore, articleID: UUID)
    throws
  {
    let folder = url.deletingLastPathComponent()
    let full = folder.appendingPathComponent("all-drafts.sqlite3")
    let single = folder.appendingPathComponent("one-draft.sqlite3")
    try SQLiteLibrary.export(from: url, to: full)
    try SQLiteLibrary.export(from: url, to: single, articleID: articleID)
    let restored = try WorkspaceStore(libraryAt: full)
    let oneDraft = try WorkspaceStore(libraryAt: single)
    let original = try requireSession(articleID, in: source)
    for exported in [restored, oneDraft] {
      let draft = try requireSession(articleID, in: exported)
      try expect(
        draft.document == original.document && draft.versions == original.versions
          && draft.rounds == original.rounds && draft.review == original.review,
        "Both exports keep rich text, image bytes, table identities, versions and review decisions")
    }
    try expect(
      restored.sessions.map(\.document) == source.sessions.map(\.document)
        && restored.examples == source.examples,
      "Full export reopens with all articles in order and their examples")
    try expect(
      oneDraft.sessions.count == 1
        && oneDraft.examples
          == source.examples.filter {
            $0.articleID == articleID
          },
      "Single-article export includes only the requested draft and its examples")
  }

  private static func incrementalAndAtomicWrites(_ url: URL) throws {
    let image = DocumentBlock(image: ImageContent(data: Data(repeating: 0xFA, count: 256 * 1024)))
    let text = DocumentBlock(text: RichTextContent(string: "原文"))
    let article = Article(title: "附图", blocks: [text, image])
    let other = Article(title: "另一篇", blocks: [DocumentBlock()])
    let store = try WorkspaceStore(libraryAt: url)
    try store.insert(article)
    try store.insert(other)
    let session = try requireSession(article.id, in: store)
    session.saveVersion(title: "带图初稿")
    try store.flush()
    try sql(
      url,
      """
      CREATE TRIGGER protect_image BEFORE UPDATE ON blocks WHEN old.id = '\(image.id)' BEGIN SELECT RAISE(ABORT, 'rewrote image'); END;
      CREATE TRIGGER protect_history BEFORE UPDATE ON history BEGIN SELECT RAISE(ABORT, 'rewrote history'); END;
      CREATE TRIGGER protect_other BEFORE UPDATE ON articles WHEN old.id = '\(other.id)' BEGIN SELECT RAISE(ABORT, 'rewrote another article'); END;
      """)
    try session.updateDocument { $0.blocks[0].text.string += "。" }
    try store.flush()
    let durable = session.document
    try sql(
      url,
      "CREATE TRIGGER full_disk BEFORE UPDATE ON blocks BEGIN SELECT RAISE(ABORT, 'simulated write failure'); END"
    )
    try session.updateDocument { $0.blocks[0].text.string += "不会静默丢失。" }
    try expectFailure("Failed transaction must throw") { try store.flush() }
    guard case .failed = store.saveStatus(for: article.id) else {
      throw Failure("The current draft must show its disk failure")
    }
    try expect(
      store.persistenceNotice != nil && session.document != durable,
      "Keep failed edits in memory and tell the UI")
    try expect(
      try requireSession(article.id, in: WorkspaceStore(libraryAt: url)).document == durable,
      "A failed block write must roll back the revision and the entire edit")
    try sql(url, "DROP TRIGGER full_disk")
    try store.flush()
    try expect(
      store.persistenceNotice == nil
        && (try requireSession(article.id, in: WorkspaceStore(libraryAt: url))).document
          == session.document,
      "Retry saves without another edit")
    try sql(
      url,
      "CREATE TRIGGER refuse_delete BEFORE DELETE ON articles BEGIN SELECT RAISE(ABORT, 'simulated delete failure'); END"
    )
    try expectFailure("Failed deletion must throw") { try store.delete(article.id) }
    try expect(
      store.session(for: article.id) != nil
        && (try WorkspaceStore(libraryAt: url)).sessions.count == 2,
      "A failed delete keeps both the local and disk copies")
  }

  private static func staleWriters(_ url: URL) throws {
    let current = try WorkspaceStore(libraryAt: url)
    let article = Article(title: "原稿", blocks: [DocumentBlock()])
    try current.insert(article)
    try current.flush()
    let stale = try WorkspaceStore(libraryAt: url)
    let editor = try requireSession(article.id, in: current)
    editor.saveVersion(title: "新增版本，不改变正文修订号")
    try current.flush()
    try requireSession(article.id, in: stale).updateDocument { $0.title = "旧窗口" }
    try expectFailure("Stale writer must not erase a new version") { try stale.flush() }
    try expectFailure("Stale writer must not delete a newer entry") { try stale.delete(article.id) }
    let intact = try requireSession(article.id, in: WorkspaceStore(libraryAt: url))
    try expect(
      intact.versions == editor.versions && intact.document == editor.document,
      "CAS conflicts preserve the winning commit")
  }

  private static func unreadableLibraries(_ url: URL) throws {
    let article = Article(
      title: "已有稿件", blocks: [DocumentBlock(text: RichTextContent(string: "不要覆盖"))])
    do {
      let store = try WorkspaceStore(libraryAt: url)
      try store.insert(article)
      try store.flush()
    }
    try sql(url, "PRAGMA user_version = 2")
    try expectFailure("Reject unsupported schema") { _ = try WorkspaceStore(libraryAt: url) }
    try sql(url, "PRAGMA user_version = 1")
    try expect(
      try requireSession(article.id, in: WorkspaceStore(libraryAt: url)).document == article,
      "Rejecting a newer library must not initialize over existing drafts")
    try sql(url, "UPDATE blocks SET payload = X'F00D'")
    let damaged = try Data(contentsOf: url)
    try expectFailure("Bad payload must not present an empty writable store") {
      _ = try WorkspaceStore(libraryAt: url)
    }
    try expect(
      try Data(contentsOf: url) == damaged, "Decoder failure leaves existing evidence untouched")
    let unrelated = url.deletingLastPathComponent().appendingPathComponent("unrelated.sqlite3")
    try sql(unrelated, "CREATE TABLE existing (id INTEGER)")
    let existing = try Data(contentsOf: unrelated)
    try expectFailure("Reject unrelated SQLite schemas") {
      _ = try WorkspaceStore(libraryAt: unrelated)
    }
    try expect(
      try Data(contentsOf: unrelated) == existing,
      "Do not initialize over another application's database")
  }

  private static func exportProtectsFiles(_ url: URL) throws {
    let store = try WorkspaceStore(libraryAt: url)
    let original = Article(title: "保留稿件", blocks: [DocumentBlock()])
    try store.insert(original)
    try store.flush()
    let library = try SQLiteLibrary(at: url)
    try expect(
      library.location.resolvingSymlinksInPath() == url.resolvingSymlinksInPath(),
      "Report the actual file used by SQLite")
    let folder = url.deletingLastPathComponent()
    let existing = folder.appendingPathComponent("existing-backup.sqlite3")
    try library.export(to: existing)
    let originalFile = try Data(contentsOf: url)
    let existingFile = try Data(contentsOf: existing)
    let hardLink = folder.appendingPathComponent("hardlink.sqlite3")
    try FileManager.default.linkItem(at: url, to: hardLink)
    let sourceLink = folder.appendingPathComponent("symlink.sqlite3")
    try FileManager.default.createSymbolicLink(at: sourceLink, withDestinationURL: url)
    let missing = folder.appendingPathComponent("missing-source.sqlite3")
    let danglingLink = folder.appendingPathComponent("dangling-link.sqlite3")
    try FileManager.default.createSymbolicLink(at: danglingLink, withDestinationURL: missing)
    let blocked = folder.appendingPathComponent("blocked.sqlite3")
    let orphan = URL(fileURLWithPath: blocked.path + "-wal")
    try Data([1, 2, 3]).write(to: orphan)
    for unsafe in [url, existing, hardLink, sourceLink, danglingLink, blocked, orphan] {
      try expectFailure("Reject unsafe export destination: \(unsafe.lastPathComponent)") {
        try library.export(to: unsafe)
      }
    }
    let invalid = folder.appendingPathComponent("invalid-export.sqlite3")
    try expectFailure("A missing source must not create an empty database") {
      try SQLiteLibrary.export(from: missing, to: invalid)
    }
    try expectFailure("Unknown articles must not produce empty exports") {
      try library.export(to: invalid, articleID: UUID())
    }
    try expect(
      try Data(contentsOf: url) == originalFile && Data(contentsOf: existing) == existingFile
        && Data(contentsOf: hardLink) == originalFile
        && Data(contentsOf: orphan) == Data([1, 2, 3]),
      "A rejected export preserves existing files including the live database")
    try sql(url, "UPDATE blocks SET payload = X'F00D'")
    try expectFailure("A malformed record must fail backup validation") {
      try library.export(to: invalid)
    }
    let wrongHistory = try SQLiteLibrary(at: folder.appendingPathComponent("wrong-history.sqlite3"))
    let version = ArticleVersion(title: "另一篇稿件", document: Article(title: "另一篇稿件", blocks: []))
    _ = try wrongHistory.save(
      LibraryArticle(
        document: original, pending: nil,
        history: .init(versions: [version], rounds: [], examples: [])),
      replacing: nil)
    for scope in [nil, original.id] {
      try expectFailure("History that Redraft cannot restore must fail backup validation") {
        try wrongHistory.export(to: invalid, articleID: scope)
      }
    }
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    try expect(
      !names.contains(missing.lastPathComponent) && !names.contains(invalid.lastPathComponent)
        && !names.contains(where: { $0.hasPrefix(".redraft-export-") }),
      "Failed backups publish no destination or private staging directory")
  }

  private static func exportWithWriteAheadLog(_ url: URL) throws {
    let image = DocumentBlock(image: ImageContent(data: Data(repeating: 0xA5, count: 1_100_000)))
    let original = Article(title: "WAL", blocks: [DocumentBlock(), image])
    do {
      let store = try WorkspaceStore(libraryAt: url)
      try store.insert(original)
      try store.flush()
    }
    try withSQL(url) { db in
      try sql(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0")
      let live = try WorkspaceStore(libraryAt: url)
      let session = try requireSession(original.id, in: live)
      let checkpointed = try Data(contentsOf: url)
      try session.updateDocument { $0.blocks[0].text.string = "只在 WAL 中的已提交正文。" }
      try live.flush()
      try expect(
        try Data(contentsOf: url) == checkpointed,
        "Arrange committed data that still lives in the WAL")

      let backup = url.deletingLastPathComponent().appendingPathComponent("portable.sqlite3")
      try SQLiteLibrary.export(from: url, to: backup)
      let files = FileManager.default
      try expect(
        !files.fileExists(atPath: backup.path + "-wal")
          && !files.fileExists(atPath: backup.path + "-shm"),
        "Export publishes a portable SQLite file")
      let moved = url.deletingLastPathComponent().appendingPathComponent("moved-backup.sqlite3")
      try files.moveItem(at: backup, to: moved)
      let reopened = try requireSession(original.id, in: WorkspaceStore(libraryAt: moved))
      try expect(
        reopened.document == session.document, "Online backup includes committed WAL pages")
    }
  }

  private struct SuggestionFixture: ReviewProviding {
    var block: UUID
    var delay: Duration = .zero
    func changes(for request: ReviewRequest) async throws -> [ReviewChange] {
      try await Task.sleep(for: delay)
      guard let original = request.article.blocks.first(where: { $0.id == block }) else {
        return []
      }
      return [
        ReviewChange(
          blockID: block, before: original.plainText, after: "编辑建议", explanation: "取舍",
          beforeBlock: original)
      ]
    }
  }

  private static func requireSession(_ id: UUID, in store: WorkspaceStore) throws -> ArticleSession
  {
    guard let session = store.session(for: id) else {
      throw Failure("Missing restored article \(id)")
    }
    return session
  }

  private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
  }

  private static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws
  {
    guard try condition() else { throw Failure(message) }
  }

  private static func expectFailure(_ message: String, _ body: () throws -> Void) throws {
    do { try body() } catch { return }
    throw Failure(message)
  }

  private static func eventually(_ message: String, _ condition: () throws -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !(try condition()) {
      guard ContinuousClock.now < deadline else { throw Failure(message) }
      try await Task.sleep(for: .milliseconds(30))
    }
  }

  private static func sql(_ url: URL, _ statement: String) throws {
    try withSQL(url) { try sql($0, statement) }
  }

  private static func withSQL(_ url: URL, _ work: (OpaquePointer) throws -> Void) throws {
    var db: OpaquePointer?
    let rc = sqlite3_open(url.path, &db)
    defer { sqlite3_close(db) }
    guard rc == SQLITE_OK, let db else { throw Failure(String(cString: sqlite3_errmsg(db))) }
    try work(db)
  }

  private static func sql(_ db: OpaquePointer, _ statement: String) throws {
    guard sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else {
      throw Failure(String(cString: sqlite3_errmsg(db)))
    }
  }
}
