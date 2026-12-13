import Darwin
import Foundation
import RedraftCore
import SQLite3

/// Uses only disposable folders. SQL builds a legacy fixture for the read-only upgrade path.
@main
@MainActor
struct LibraryPersistenceTests {
  static func main() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try await blankPaperAndAutosave(subfolder("drafts", in: folder))
    try await archiveAndReview(subfolder("review", in: folder))
    try sidebarFolders(subfolder("sidebar", in: folder))
    try externalEditsAndRefresh(subfolder("external", in: folder))
    try externalAttachments(subfolder("attachments", in: folder))
    try atomicFailureAndRetry(subfolder("faults", in: folder))
    try staleWritersAndTrash(subfolder("conflicts", in: folder))
    try unreadableFilesAndLinks(subfolder("unreadable", in: folder))
    try ideaDraftsHaveTitlesAndTheirOwnFolder(subfolder("ideas", in: folder))
    try migration(
      subfolder("migration", in: folder), from: folder.appendingPathComponent("legacy.sqlite3"))
    print("Markdown folder: 10 scenarios passed")
  }

  private static func sidebarFolders(_ url: URL) throws {
    let store = try WorkspaceStore(libraryAt: url)
    let model = WorkspaceViewModel(store: store, reviewProvider: DemoReviewProvider())
    model.newArticle()
    model.renameArticle("首页")
    try store.flush()
    let original = model.currentArticle!.id
    model.createFolder(named: "  随笔  ")
    try expect(
      model.state.presentation == .gallery && model.state.folder == "随笔"
        && model.filteredArticles.isEmpty,
      "A new folder should open its own gallery")
    model.createArticle()
    let draft = model.currentArticle!.id
    try expect(model.filteredArticles.isEmpty, "Blank paper must not create a file")
    model.renameArticle("小满")
    try expect(
      model.filteredArticles.map(\.id) == [draft], "Pending drafts belong in the chosen folder")
    model.browseFolder(nil)
    try store.flush()
    let file = try requireURL(draft, in: store)
    try expect(
      file.deletingLastPathComponent().lastPathComponent == "随笔",
      "Browsing cannot redirect an in-flight save")
    model.browseFolder("随笔")
    model.state.articleQuery = "首页"
    try expect(model.filteredArticles.map(\.id) == [original], "Search reaches all folders")
    model.openArticle(original)
    try expect(
      model.state.presentation == .editor && model.state.articleQuery.isEmpty
        && model.state.folder == nil,
      "Opening a search match must reveal its writing surface")
    model.showList()
    model.browseFolder("随笔")
    try expect(
      model.state.presentation == .list && model.currentArticle?.id == draft,
      "List and selection must follow the folder")
    try store.createFolder(named: "空目录")
    for name in ["../其他", ".redraft", "assets", "attachments", "随笔", "目录/嵌套", "应用.app"] {
      try expectFailure("Invalid or existing folder: \(name)") {
        try store.createFolder(named: name)
      }
    }
    let outside = try subfolder("external-target", in: url.deletingLastPathComponent())
    let shortcut = url.appendingPathComponent("替身")
    try FileManager.default.createSymbolicLink(at: shortcut, withDestinationURL: outside)
    let reopened = try WorkspaceStore(libraryAt: url)
    try expect(
      Set(reopened.folders) == ["随笔", "空目录"] && reopened.folderName(for: draft) == "随笔",
      "Expected visible folders after reopening. Found \(reopened.folders) and draft folder \(reopened.folderName(for: draft) ?? "-")"
    )
    try reopened.insert(Article(title: "不能写到外面", blocks: [DocumentBlock()]), in: "替身")
    try expectFailure("Do not save via symbolic links") { try reopened.flush() }
    try expect(
      try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty,
      "No external writes")
  }

  private static func ideaDraftsHaveTitlesAndTheirOwnFolder(_ url: URL) throws {
    let store = try WorkspaceStore(libraryAt: url)
    let ideaFolder = url.appendingPathComponent(WorkspaceStore.ideaFolderName, isDirectory: true)
    let externalFolder = try subfolder("outside-ideas", in: url.deletingLastPathComponent())
    let source = "\n  给阳台做一张记录卡。每天记一次。\n第二段"
    let expectedTitle = "给阳台做一张记录卡"
    let id = UUID()

    try FileManager.default.createSymbolicLink(at: ideaFolder, withDestinationURL: externalFolder)
    try expectFailure("An idea folder link must never redirect creation outside the library") {
      _ = try store.prepareIdeaDraft(id: id, text: source, allowCreation: true)
    }
    try expect(
      try FileManager.default.contentsOfDirectory(atPath: externalFolder.path).isEmpty,
      "Rejecting the destination leaves the target folder untouched")
    try FileManager.default.removeItem(at: ideaFolder)

    let ordinary = Article(title: expectedTitle, blocks: [DocumentBlock(text: .init(string: "正文"))])
    try store.insert(ordinary)
    try store.flush()
    try expect(
      try store.prepareIdeaDraft(id: id, text: source, allowCreation: true),
      "Retry after restoring a usable destination")
    guard let file = store.articleLocation(for: id) else {
      throw Failure("Missing idea draft file")
    }
    let draft = try requireSession(id, in: store)
    try expect(
      draft.document.title == expectedTitle
        && file.deletingPathExtension().lastPathComponent == expectedTitle
        && file.deletingLastPathComponent().path
          == ideaFolder.standardizedFileURL.resolvingSymlinksInPath().path
        && store.isInIdeaFolder(id) && !store.isInIdeaFolder(ordinary.id),
      "Use a first-sentence title and group only files physically inside the idea folder")
    try expect(
      try String(contentsOf: file, encoding: .utf8).hasPrefix("# \(expectedTitle)\n"),
      "The title is a real editable Markdown heading")

    let longIdea = UUID()
    let glyph = "👩🏽‍💻"
    try expect(
      try store.prepareIdeaDraft(
        id: longIdea, text: String(repeating: glyph, count: 40), allowCreation: true),
      "Unicode titles should be writable")
    try expect(
      try requireSession(longIdea, in: store).document.title == String(repeating: glyph, count: 28),
      "A title cap must keep complete graphemes")

    let legacy = Article(title: "", blocks: [DocumentBlock(text: .init(string: "旧的正文"))])
    try store.insert(legacy)
    try store.flush()
    let originalLocation = store.articleLocation(for: legacy.id)
    try expect(
      try store.prepareIdeaDraft(id: legacy.id, text: "原始灵感！其他句子", allowCreation: false),
      "Explicitly opening an old linked untitled manuscript can fill its title")
    let reopened = try WorkspaceStore(libraryAt: url)
    let old = try requireSession(legacy.id, in: reopened)
    try expect(
      old.document.title == "原始灵感" && old.document.blocks.first?.plainText == "旧的正文"
        && originalLocation != nil && reopened.articleLocation(for: legacy.id) == originalLocation
        && !reopened.isInIdeaFolder(legacy.id),
      "Backfill once in place while retaining the previously edited body")
    try old.updateDocument { $0.title = "作者自己的标题" }
    try reopened.flush()
    _ = try reopened.prepareIdeaDraft(id: legacy.id, text: source, allowCreation: false)
    try expect(
      try requireSession(legacy.id, in: reopened).document.title == "作者自己的标题",
      "Later openings preserve a custom title")
    try old.updateDocument { $0.title = "" }
    try reopened.flush()
    let coldStart = try WorkspaceStore(libraryAt: url)
    _ = try coldStart.prepareIdeaDraft(id: legacy.id, text: source, allowCreation: false)
    try expect(
      try requireSession(legacy.id, in: coldStart).document.title.isEmpty,
      "A title intentionally cleared after the one-time backfill remains empty after restart")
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
      "Nested types, editor metadata, cell IDs and inline marks survive Markdown and its hidden companion record"
    )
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
    let publicURL = try requireURL(article.id, in: next)
    let publicBody = try String(contentsOf: publicURL, encoding: .utf8)
    try expect(
      publicBody.contains("混排稿") && publicBody.contains("| 地区 | 温度 |")
        && publicBody.contains("assets/redraft/") && !publicBody.contains("待定取舍"),
      "Finder Markdown contains the active draft, attachments and table but no private review data")
    try finished.updateDocument { $0.title = "未立即落盘的改名" }
    try next.delete(article.id)
    try next.flush()
    let remaining = try WorkspaceStore(libraryAt: url)
    try expect(
      remaining.sessions.map(\.document) == [second.document] && remaining.examples.count == 1
        && remaining.examples.first?.articleID == later.id,
      "Deleting a dirty article removes just its blocks, history and examples without resurrection")
  }

  private static func externalEditsAndRefresh(_ url: URL) throws {
    let nested = try subfolder("2026", in: url)
    let file = nested.appendingPathComponent("读写.MARKDOWN")
    let original = "# 工作日志\n\n先由其他编辑器写入。\n"
    try original.write(to: file, atomically: true, encoding: .utf8)
    let store = try WorkspaceStore(libraryAt: url)
    let session = try onlySession(store)
    let id = session.document.id
    try expect(
      session.document.title == "工作日志" && store.articleLocation(for: id)?.path == file.path,
      "Nested files and case-insensitive Markdown extensions open in place")
    try store.reloadFolder()
    try expect(store.session(for: id) === session, "Refresh preserves the live unmodified session")
    try expect(
      try String(contentsOf: file, encoding: .utf8) == original,
      "Opening and refreshing an external file never rewrites it")
    let mark = session.document.blocks[0].id
    try session.updateDocument { $0.marks[mark] = "旧批注" }
    let version = session.saveVersion(title: "外部编辑前")
    try store.flush()
    try "# 外部更新\n\n另一位作者刚写入。\n".write(to: file, atomically: true, encoding: .utf8)
    try store.reloadFolder()
    let reloaded = try requireSession(id, in: store)
    try expect(
      reloaded !== session && reloaded.document.title == "外部更新"
        && reloaded.document.blocks[0].plainText == "另一位作者刚写入。"
        && reloaded.document.marks.isEmpty && reloaded.versions == [version],
      "Reload external bytes, retire a stale mark and preserve safe history")
    let revision = reloaded.document.revisionID
    try store.reloadFolder()
    try expect(
      store.session(for: id) === reloaded && reloaded.document.revisionID == revision,
      "A repeated refresh does not synthesize a new pending revision")
    let moved = nested.appendingPathComponent("改名后.md")
    try FileManager.default.moveItem(at: file, to: moved)
    try store.reloadFolder()
    let movedSession = try onlySession(store)
    try expect(
      movedSession.document.title == "外部更新"
        && store.articleLocation(for: movedSession.document.id)?.path == moved.path,
      "Finder renames are reflected without recreating the prior path")
  }

  private static func externalAttachments(_ url: URL) throws {
    let file = url.appendingPathComponent("插图.md")
    let assets = try subfolder("assets", in: url)
    let image = assets.appendingPathComponent("白 空.png")
    try "# 插图\n\n![白图](assets/白%20空.png)\n".write(to: file, atomically: true, encoding: .utf8)
    let store = try WorkspaceStore(libraryAt: url)
    let initial = try onlySession(store)
    try expect(
      initial.document.blocks.allSatisfy { $0.image == nil },
      "A missing image is still a readable Markdown link")
    let png = Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIHWP4z8DwHwAFgAI/ScLttAAAAABJRU5ErkJggg=="
    )!
    try png.write(to: image)
    try store.reloadFolder()
    let loaded = try onlySession(store)
    try expect(
      loaded.document.blocks.compactMap(\.image).first?.data == png,
      "An arriving relative attachment invalidates the read cache")
    try loaded.updateDocument { $0.title = "修改稿" }
    try store.flush()
    let reopened = try requireSession(loaded.document.id, in: WorkspaceStore(libraryAt: url))
    try expect(
      reopened.document == loaded.document, "Image bytes and the relative reference reopen together"
    )
    try expect(
      try Data(contentsOf: image) == png,
      "Saving a document never rewrites its external image file")
    try FileManager.default.removeItem(at: image)
    try loaded.updateDocument { $0.title = "不能重造刚从磁盘移走的附件" }
    try expectFailure("Attachment removal must be treated as an external edit") {
      try store.flush()
    }
    try expect(
      !FileManager.default.fileExists(atPath: image.path), "External deletion remains respected")
  }

  private static func atomicFailureAndRetry(_ url: URL) throws {
    let child = try subfolder("原稿路径", in: url)
    let file = child.appendingPathComponent("记录.md")
    try "# 原稿\n\n保存前。\n".write(to: file, atomically: true, encoding: .utf8)
    let store = try WorkspaceStore(libraryAt: url)
    let session = try onlySession(store)
    let history = session.saveVersion(title: "原稿版本")
    try session.updateDocument { $0.title = "已经保存" }
    try store.flush()
    let previous = try Data(contentsOf: file)
    try session.updateDocument { $0.title = "重试保存" }
    if geteuid() != 0 {
      let fm = FileManager.default
      try fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: child.path)
      do {
        defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: child.path) }
        try expectFailure("Markdown write should fail after preparing the record") {
          try store.flush()
        }
        guard case .failed = store.saveStatus(for: session.document.id) else {
          throw Failure("A failed autosave must be visible")
        }
        let reopened = try onlySession(WorkspaceStore(libraryAt: url))
        try expect(
          try Data(contentsOf: file) == previous && reopened.document.title == "已经保存"
            && reopened.versions == [history],
          "Both Markdown and the matching old history survive a partial write")
      }
    }
    try store.flush()
    try expect(
      store.saveStatus(for: session.document.id) == .saved
        && (try onlySession(WorkspaceStore(libraryAt: url))).document == session.document,
      "The same in-memory edits save when access returns")
  }

  private static func staleWritersAndTrash(_ url: URL) throws {
    let first = Article(title: "同名", blocks: [DocumentBlock(text: .init(string: "第一篇"))])
    let second = Article(title: "同名", blocks: [DocumentBlock(text: .init(string: "第二篇"))])
    let store = try WorkspaceStore(libraryAt: url)
    try store.insert(first)
    try store.insert(second)
    try store.flush()
    let firstURL = try requireURL(first.id, in: store)
    let secondURL = try requireURL(second.id, in: store)
    try expect(firstURL != secondURL, "New drafts with the same title are peers, not overwrites")
    let stale = try WorkspaceStore(libraryAt: url)
    let session = try requireSession(first.id, in: store)
    let version = session.saveVersion(title: "新增版本，正文未变")
    try store.flush()
    try requireSession(first.id, in: stale).updateDocument { $0.title = "过期窗口" }
    try expectFailure("A stale writer must not erase a new version without a text change") {
      try stale.flush()
    }
    try expectFailure("A stale writer must not delete a newer revision") {
      try stale.delete(first.id)
    }
    let intact = try requireSession(first.id, in: WorkspaceStore(libraryAt: url))
    try expect(
      intact.versions == [version] && intact.document == session.document,
      "The winning write is intact")
    let staleText = try WorkspaceStore(libraryAt: url)
    try requireSession(second.id, in: staleText).updateDocument { $0.title = "本机还在编辑" }
    let outside = "# Finder 标题\n\n外部新内容。\n"
    try outside.write(to: secondURL, atomically: true, encoding: .utf8)
    try expectFailure("An outside edit must survive pending autosave") {
      try staleText.reloadFolder()
    }
    try expect(
      try String(contentsOf: secondURL, encoding: .utf8) == outside
        && staleText.session(for: second.id)?.document.title == "本机还在编辑",
      "An external conflict keeps both sources available")
    try store.delete(first.id)
    let trash = url.appendingPathComponent(".redraft/trash")
    let folders = try FileManager.default.contentsOfDirectory(
      at: trash, includingPropertiesForKeys: nil)
    guard let entry = folders.first else { throw Failure("Missing recovery copy") }
    let moved = entry.appendingPathComponent(firstURL.lastPathComponent)
    try expect(
      !FileManager.default.fileExists(atPath: firstURL.path)
        && (try String(contentsOf: moved, encoding: .utf8)).contains("第一篇"),
      "Deleting moves the actual source into recoverable storage")
    try FileManager.default.moveItem(at: moved, to: firstURL)
    try store.reloadFolder()
    try expect(
      store.session(for: first.id)?.versions == [version],
      "Moving a trashed file back restores its history")
  }

  private static func unreadableFilesAndLinks(_ url: URL) throws {
    let valid = url.appendingPathComponent("可读.md")
    let invalid = url.appendingPathComponent("不可读.md")
    let linked = url.appendingPathComponent("链接.md")
    let nestedAssets = try subfolder("attachments", in: url)
    try "正文。\n".write(to: valid, atomically: true, encoding: .utf8)
    try "附件中的说明。\n".write(
      to: nestedAssets.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
    try Data([255, 254, 255]).write(to: invalid)
    try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: valid)
    let store = try WorkspaceStore(libraryAt: url)
    try expect(
      store.sessions.count == 1 && store.persistenceNotice?.contains("不可读.md") == true,
      "One non-UTF8 file is reported without blocking regular drafts or following symlinks")
    let session = try onlySession(store)
    try Data([255]).write(to: valid)
    try store.reloadFolder()
    try expect(
      store.session(for: session.document.id) === session,
      "A temporary read error retains the live draft")
    try session.updateDocument { $0.title = "保留不可读源" }
    try expectFailure("A malformed outside source must not be overwritten") { try store.flush() }
    try expect(try Data(contentsOf: valid) == Data([255]), "The unreadable source is unchanged")
  }

  private static func migration(_ folder: URL, from source: URL) throws {
    struct OldHeader: Encodable {
      let metadata: Article
      let blockIDs: [UUID]
    }
    let paragraph = DocumentBlock(text: .init(string: "从旧稿迁移。"))
    let image = DocumentBlock(image: .init(data: Data([0, 1, 2, 3]), caption: "旧图"))
    let table = DocumentBlock(table: .init(rows: [["栏一", "栏二"], ["1", "2"]]))
    let old = Article(
      title: "可带走的历史", blocks: [paragraph, image, table], marks: [paragraph.id: "批注"])
    let version = ArticleVersion(title: "正式旧版", document: old)
    let id = old.id.uuidString
    var metadata = old
    metadata.blocks = []
    let encoder = JSONEncoder()
    func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    let header = try hex(
      encoder.encode(OldHeader(metadata: metadata, blockIDs: old.blocks.map(\.id))))
    let history = try hex(encoder.encode(LibraryArticle.History(versions: [version])))
    try sql(
      source,
      """
      PRAGMA application_id=0x52444654; PRAGMA user_version=1;
      CREATE TABLE articles (id TEXT PRIMARY KEY NOT NULL, token TEXT NOT NULL, header BLOB NOT NULL);
      CREATE TABLE blocks (article_id TEXT NOT NULL REFERENCES articles(id), id TEXT NOT NULL, payload BLOB NOT NULL, PRIMARY KEY (article_id,id));
      CREATE TABLE history (article_id TEXT PRIMARY KEY NOT NULL REFERENCES articles(id), payload BLOB NOT NULL);
      INSERT INTO articles VALUES ('\(id)', '\(UUID())', X'\(header)');
      INSERT INTO history VALUES ('\(id)', X'\(history)');
      """)
    for block in old.blocks {
      let payload = try hex(encoder.encode(block))
      try sql(source, "INSERT INTO blocks VALUES ('\(id)', '\(block.id)', X'\(payload)')")
    }
    let sourceBefore = try Data(contentsOf: source)
    let store = try WorkspaceStore(libraryAt: folder)
    try expect(
      try store.importLegacyLibrary(at: source) == 1, "Legacy import produces the active Markdown")
    let migrated = try requireSession(old.id, in: store)
    let file = try requireURL(old.id, in: store)
    try expect(
      migrated.document == old && migrated.versions == [version]
        && (try String(contentsOf: file, encoding: .utf8)).contains("| 栏一 | 栏二 |"),
      "Migration retains IDs, versions, history and portable text, assets and tables")
    try expect(
      try store.importLegacyLibrary(at: source) == 0, "Repeating a completed migration is harmless")
    try FileManager.default.removeItem(at: file)
    try store.reloadFolder()
    try expect(
      try store.importLegacyLibrary(at: source) == 0,
      "A deleted migrated draft is never recreated automatically")
    try expect(
      try Data(contentsOf: source) == sourceBefore && store.sessions.isEmpty,
      "Migration leaves the source in place and respects later deletion")
  }

  private static func subfolder(_ name: String, in root: URL) throws -> URL {
    let folder = root.appendingPathComponent(name, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    return folder
  }

  private static func onlySession(_ store: WorkspaceStore) throws -> ArticleSession {
    guard store.sessions.count == 1, let first = store.sessions.first else {
      throw Failure("Expected exactly one session")
    }
    return first
  }

  private static func requireURL(_ id: UUID, in store: WorkspaceStore) throws -> URL {
    guard let url = store.articleLocation(for: id) else { throw Failure("No public Markdown path") }
    return url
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
