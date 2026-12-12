import AppKit
import Combine
import RedraftCore

/// Run with the App model and view-model sources, outside the application target.
@main
struct WorkspaceStateTests {
  @MainActor
  static func main() async throws {
    try articleSelectionAndDeletion()
    try revealsSavedFilesWithoutChangingTheOpenArticle()
    try unicodeSelectionAndMarking()
    try reviewDecisions()
    try partialAndBulkAdoption()
    try examplesAndSnapshots()
    try sheetActionsStayScoped()
    try await mixedContentDecisionsStayIndependent()
    try await cancellationIsArticleScoped()
    try await writingThroughAdoption()
    try await unknownTextDoesNotInventSuggestions()
    try injectedSourcesAndSharedOwnership()
    try documentEditsAcrossWindows()
    try await sharedReviewLifecycle()
    try sharedReferencesStayValid()
    try await injectedReviewResultsAndFailures()
    try await proofreadingFollowsCurrentDraft()
    try await writingAgentFollowsDraftAndCreatesIndependentFile()
    try await recoversWritingJournalAndKeepsUnreadableArchive()
    try await quietRevisionTracksTheCurrentManuscript()
    try await opensOnePersistentDraftPerIdea()
    try await syncsIdeaDraftWithoutLeavingOrSavingTheCurrentManuscript()
    try await ideaTitlesUseOnlyTheOriginalInspiration()
    try await ideaTitlesKeepFallbackWhenNoSuggestionIsAvailable()
    try await ideaTitleSuggestionsRespectManualEditsAndShutdown()
    print("Workspace UI state: 25 scenarios passed")
  }

  @MainActor
  private static func revealsSavedFilesWithoutChangingTheOpenArticle() throws {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .resolvingSymlinksInPath()
    let ideas = folder.appendingPathComponent(WorkspaceStore.ideaFolderName)
    try fm.createDirectory(at: ideas, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder) }
    let first = folder.appendingPathComponent("原稿 1.md")
    let second = ideas.appendingPathComponent("原稿 2.MARKDOWN")
    for file in [first, second] {
      try "# 同名标题\n\n这是一篇稿件。".write(to: file, atomically: true, encoding: .utf8)
    }
    let store = try WorkspaceStore(libraryAt: folder)
    var revealed: [URL] = []
    let model = WorkspaceViewModel(
      store: store, reviewProvider: NoReviewProvider(), selectInFinder: { revealed.append($0) })
    guard let open = model.articles.first(where: { model.articleLocation(for: $0.id) == first }),
      let other = model.articles.first(where: { model.articleLocation(for: $0.id) == second })
    else { throw PaperTestFailure(message: "Expected two independently located files") }
    model.selectArticle(open.id)
    model.selectBlock(open.blocks[0].id)
    model.state.articleQuery = "同名"
    model.revealArticle(other.id)
    try expect(
      revealed == [second] && model.currentArticle?.id == open.id
        && model.selectedBlock?.id == open.blocks[0].id && model.state.articleQuery == "同名",
      "Revealing a search result must preserve the active draft, selection and filter")

    model.renameArticle("标题改了，文件名保留")
    try store.flush()
    model.revealArticle()
    try expect(revealed == [second, first], "Reveal the actual stored file after a title change")
    try fm.moveItem(at: first, to: folder.appendingPathComponent("已改名.md"))
    model.showSheet(.libraryStorage)
    model.revealArticle()
    try expect(
      revealed.count == 2 && model.state.sheet == nil
        && model.notice?.contains(first.lastPathComponent) == true
        && model.notice?.contains("重新读取稿件文件夹") == true,
      "An external move must offer recovery without opening a stale path")

    model.newArticle()
    model.revealArticle()
    try expect(
      model.articleLocation == nil && revealed.count == 2,
      "Untouched drafts have no file to reveal")
    model.renameArticle("新稿")
    try store.flush()
    model.revealArticle()
    try expect(
      revealed == [second, first, folder.appendingPathComponent("新稿.md")],
      "The current draft becomes available in Finder after its first save")
  }

  @MainActor
  private static func syncsIdeaDraftWithoutLeavingOrSavingTheCurrentManuscript() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try WorkspaceStore(libraryAt: folder)
    let domain = "redraft.test." + UUID().uuidString
    let preferences = UserDefaults(suiteName: domain)!
    defer { preferences.removePersistentDomain(forName: domain) }
    let runtime = ControlledIdeaTitleAgent()
    let model = ideaTitleWorkspace(store, runtime: runtime, preferences: preferences, in: folder)
    defer { model.stopAgentWork() }
    let originalBlock = DocumentBlock(text: .init(string: "先前保存的内容"))
    let manuscript = Article(title: "正在写的稿件", blocks: [originalBlock])
    try store.insert(manuscript)
    try store.flush()
    let staleStore = try WorkspaceStore(libraryAt: folder)
    let staleModel = WorkspaceViewModel(store: staleStore, reviewProvider: NoReviewProvider())
    model.selectArticle(manuscript.id)
    guard let current = store.session(for: manuscript.id),
      let manuscriptFile = store.articleLocation(for: manuscript.id)
    else { throw PaperTestFailure(message: "Missing active fixture") }
    model.state.articleQuery = "当前筛选"
    model.composingInEditor = true
    TestSupport.replaceText(model, originalBlock.id, "还留在编辑器的内容")
    var checkpoints = 0
    model.editorCheckpoint = { checkpoints += 1 }

    let id = UUID()
    let source = "给旧火车站做一张导览图。\n标出附近的几家书店。"
    try model.syncIdeaDraft(id: id, text: source, suggestTitle: false)
    guard let file = store.articleLocation(for: id) else {
      throw PaperTestFailure(message: "Missing idea Markdown")
    }
    let body = try String(contentsOf: file, encoding: .utf8)
    let savedManuscript = try String(contentsOf: manuscriptFile, encoding: .utf8)
    try expect(
      checkpoints == 0 && model.state.selectedArticleID == manuscript.id
        && model.state.articleQuery == "当前筛选" && model.composingInEditor
        && model.ideaDraftFocusRequest == nil && store.session(for: manuscript.id) === current
        && current.document.blocks.first?.plainText == "还留在编辑器的内容",
      "Background sync keeps the active draft, editor state, and checkpoint intact")
    try expect(
      savedManuscript.contains("先前保存的内容") && store.saveStatus(for: manuscript.id) == .saving
        && file.deletingLastPathComponent().lastPathComponent == WorkspaceStore.ideaFolderName
        && body.contains("# 给旧火车站做一张导览图") && body.contains("标出附近的几家书店"),
      "Only the new idea is saved immediately")

    try staleModel.syncIdeaDraft(id: id, text: "重试不能替换原文。", suggestTitle: false)
    try expect(
      staleStore.articleLocation(for: id) == file
        && staleModel.articles.filter { $0.id == id }.count == 1
        && staleStore.session(for: id)?.document.blocks.first?.plainText == "给旧火车站做一张导览图。",
      "Retrying from a stale workspace adopts the same stored draft")

    await Task.yield()
    let startupRequestCount = await runtime.requests.count
    try expect(startupRequestCount == 0, "Backlog sync does not contact the title runtime")
    try model.syncIdeaDraft(id: id, text: source, suggestTitle: true)
    try await untilAgent("Explicit sync did not request a title") { await runtime.pending }
    await runtime.reply(.success("旧火车站的书店地图"))
    try await untilAgent("The title was not saved to the background draft") {
      store.session(for: id)?.document.title == "旧火车站的书店地图"
    }
    try expect(
      checkpoints == 0 && model.currentArticle?.id == manuscript.id && model.composingInEditor,
      "Saving the background suggestion also leaves the current editor alone")

    model.composingInEditor = false
    try await model.openIdeaDraft(id: id, text: source, allowCreation: false)
    try expect(
      model.currentArticle?.id == id && model.articleLocation == file
        && model.ideaDraftFocusRequest?.articleID == id && checkpoints == 1,
      "Opening the idea explicitly navigates to the draft created during sync")
  }

  @MainActor
  private static func opensOnePersistentDraftPerIdea() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = try WorkspaceStore(libraryAt: folder)
    let model = WorkspaceViewModel(store: store, reviewProvider: NoReviewProvider())
    let staleModel = try WorkspaceViewModel(
      store: WorkspaceStore(libraryAt: folder), reviewProvider: NoReviewProvider())
    let firstBlock = DocumentBlock(text: .init(string: "正在写的稿件"))
    let manuscript = Article(title: "手记", blocks: [firstBlock])
    try store.insert(manuscript)
    model.selectArticle(manuscript.id)
    let ideaID = UUID()
    let original = "# 字面星号与 *笔记*\n\n第二段🪴"
    let expectedParagraphs = ["# 字面星号与 *笔记*", "", "第二段🪴"]
    model.editorCheckpoint = { throw PaperTestFailure(message: "等待确认输入") }
    do {
      try await model.openIdeaDraft(id: ideaID, text: original, allowCreation: true)
      throw PaperTestFailure(message: "A failed checkpoint must block creating the draft")
    } catch {
      try expect(error.localizedDescription == "等待确认输入", "Report the blocked checkpoint")
    }
    try expect(
      model.currentArticle?.id == manuscript.id && store.session(for: ideaID) == nil,
      "The current writer and unsaved article remain selected")

    var checkpoints = 0
    model.editorCheckpoint = { [weak model] in
      checkpoints += 1
      if let model { TestSupport.replaceText(model, firstBlock.id, "已确认的正文") }
    }
    try await model.openIdeaDraft(id: ideaID, text: original, allowCreation: true)
    model.editorCheckpoint = nil
    try expect(
      checkpoints == 1 && model.currentArticle?.id == ideaID
        && model.currentArticle?.title == "# 字面星号与 *笔记*"
        && model.currentArticle?.blocks.map(\.plainText) == expectedParagraphs
        && model.articleLocation?.deletingLastPathComponent().lastPathComponent == "灵感"
        && model.currentSaveStatus == .saved,
      "Seed the destination with literal text and persist before returning")
    guard let focus = model.ideaDraftFocusRequest,
      let firstIdeaBlock = model.currentArticle?.blocks.first
    else { throw PaperTestFailure(message: "Opening an idea requests focus for its new body") }
    TestSupport.replaceText(model, firstIdeaBlock.id, "已经改过的正文")
    try store.flush()

    try await staleModel.openIdeaDraft(id: ideaID, text: original, allowCreation: true)
    try expect(
      staleModel.currentArticle?.blocks.first?.plainText == "已经改过的正文"
        && staleModel.articles.filter { $0.id == ideaID }.count == 1,
      "A stale workspace must discover the file before creating a second copy")

    let reloadedStore = try WorkspaceStore(libraryAt: folder)
    let reloaded = WorkspaceViewModel(store: reloadedStore, reviewProvider: NoReviewProvider())
    try expect(
      reloadedStore.session(for: manuscript.id)?.document.blocks.first?.plainText == "已确认的正文",
      "The prior document was saved before switching")
    try await reloaded.openIdeaDraft(id: ideaID, text: original, allowCreation: false)
    try expect(
      reloaded.currentArticle?.id == ideaID
        && reloaded.currentArticle?.blocks.map(\.plainText) == ["已经改过的正文", "", "第二段🪴"]
        && reloaded.ideaDraftFocusRequest?.id != focus.id,
      "Reopening after restart uses the saved UUID and requests fresh focus")
    try reloadedStore.delete(ideaID)
    do {
      try await reloaded.openIdeaDraft(id: ideaID, text: original, allowCreation: false)
      throw PaperTestFailure(
        message: "A previously opened draft should not be automatically recreated")
    } catch {
      try expect(error.localizedDescription.contains("找不到"), "Explain the missing linked draft")
    }
    try expect(reloadedStore.session(for: ideaID) == nil, "Preserve deletion on repeat open")
  }

  @MainActor
  private static func ideaTitlesUseOnlyTheOriginalInspiration() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let domain = "redraft.test." + UUID().uuidString
    let preferences = UserDefaults(suiteName: domain)!
    defer { preferences.removePersistentDomain(forName: domain) }
    let store = try WorkspaceStore(libraryAt: folder)
    let runtime = ControlledIdeaTitleAgent()
    let id = UUID()
    let original = "想去街角的旧书店。\n记一记读者夹在书里的便条。"
    let editedBody = "把笔记整理成访谈。"

    let offline = WorkspaceViewModel(store: store, reviewProvider: NoReviewProvider())
    try await offline.openIdeaDraft(id: id, text: original, allowCreation: true)
    guard let firstBlock = offline.currentArticle?.blocks.first else {
      throw PaperTestFailure(message: "Missing first idea paragraph")
    }
    TestSupport.replaceText(offline, firstBlock.id, editedBody)
    try store.flush()

    let online = ideaTitleWorkspace(store, runtime: runtime, preferences: preferences, in: folder)
    try await online.openIdeaDraft(id: id, text: original, allowCreation: false)
    try expect(
      online.currentArticle?.title == "想去街角的旧书店",
      "Opening does not wait for the model before showing the default title")
    try await untilAgent("The title request did not start") { await runtime.pending }
    let request = await runtime.requests.first
    try expect(
      request?.turn.prompt.contains(original) == true
        && request?.turn.prompt.contains(editedBody) == false
        && request?.turn.resume == false && request?.toolCount == 0
        && online.agent.exchanges.isEmpty,
      "Send only the saved inspiration in a fresh turn without manuscript tools")

    await runtime.reply(.success("“旧书里的便条”"))
    try await untilAgent("The suggestion did not become the title") {
      online.currentArticle?.title == "旧书里的便条"
    }
    try expect(
      online.currentArticle?.blocks.map(\.plainText) == [editedBody, "记一记读者夹在书里的便条。"],
      "Accepting a title leaves every paragraph as the author last edited it")
    try await online.checkpointAndSave()
    online.stopAgentWork()

    let reopenedStore = try WorkspaceStore(libraryAt: folder)
    let reopened = ideaTitleWorkspace(
      reopenedStore, runtime: runtime, preferences: preferences, in: folder)
    defer { reopened.stopAgentWork() }
    try await reopened.openIdeaDraft(id: id, text: original, allowCreation: false)
    try await Task.sleep(for: .milliseconds(100))
    let requestCount = await runtime.requests.count
    try expect(
      reopened.currentArticle?.title == "旧书里的便条" && requestCount == 1,
      "A saved model title survives reopening and does not trigger a second request")
  }

  @MainActor
  private static func ideaTitlesKeepFallbackWhenNoSuggestionIsAvailable() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let domain = "redraft.test." + UUID().uuidString
    let preferences = UserDefaults(suiteName: domain)!
    defer { preferences.removePersistentDomain(forName: domain) }
    let store = try WorkspaceStore(libraryAt: folder)
    let runtime = ControlledIdeaTitleAgent()
    let model = ideaTitleWorkspace(store, runtime: runtime, preferences: preferences, in: folder)
    defer { model.stopAgentWork() }
    let original = "周末用一天采集海边的声音。整理成一张地图。"
    let fallback = "周末用一天采集海边的声音"
    let cases: [Result<String, ControlledIdeaTitleAgent.Failure>] = [
      .failure(.offline), .success("候选标题一\n候选标题二"),
    ]
    for answer in cases {
      let id = UUID()
      try await model.openIdeaDraft(id: id, text: original, allowCreation: true)
      try await untilAgent("The fallback test did not reach the runtime") { await runtime.pending }
      await runtime.reply(answer)
      try await Task.sleep(for: .milliseconds(100))
      let reopened = try WorkspaceStore(libraryAt: folder)
      try expect(
        model.currentArticle?.title == fallback
          && reopened.session(for: id)?.document.title == fallback,
        "An unavailable model or invalid output preserves the displayed and saved title")
    }
  }

  @MainActor
  private static func ideaTitleSuggestionsRespectManualEditsAndShutdown() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let domain = "redraft.test." + UUID().uuidString
    let preferences = UserDefaults(suiteName: domain)!
    defer { preferences.removePersistentDomain(forName: domain) }
    let store = try WorkspaceStore(libraryAt: folder)
    let runtime = ControlledIdeaTitleAgent()
    let model = ideaTitleWorkspace(store, runtime: runtime, preferences: preferences, in: folder)
    defer { model.stopAgentWork() }
    let original = "沿河走到旧火车站。问一下谁还记得末班车。"
    let fallback = "沿河走到旧火车站"
    let edited = UUID()
    try await model.openIdeaDraft(id: edited, text: original, allowCreation: true)
    try await untilAgent("The title request did not start for the manually renamed draft") {
      await runtime.pending
    }
    model.renameArticle("我自己的标题")
    model.renameArticle(fallback)
    await runtime.reply(.success("河畔末班车"))
    try await Task.sleep(for: .milliseconds(100))
    try await model.checkpointAndSave()

    let reopenedStore = try WorkspaceStore(libraryAt: folder)
    let reopened = ideaTitleWorkspace(
      reopenedStore, runtime: runtime, preferences: preferences, in: folder)
    defer { reopened.stopAgentWork() }
    try await reopened.openIdeaDraft(id: edited, text: original, allowCreation: false)
    try await Task.sleep(for: .milliseconds(100))
    let requestCount = await runtime.requests.count
    try expect(
      reopened.currentArticle?.title == fallback && requestCount == 1,
      "A manually restored default is the author's title and stays protected after reopening")

    let switched = UUID()
    try await reopened.openIdeaDraft(id: switched, text: original, allowCreation: true)
    try await untilAgent("The title request did not start before shutdown") {
      await runtime.pending
    }
    reopened.stopAgentWork()
    await runtime.reply(.success("旧车站的回声"))
    try await Task.sleep(for: .milliseconds(100))
    let persisted = try WorkspaceStore(libraryAt: folder)
    try expect(
      reopened.currentArticle?.title == fallback
        && persisted.session(for: switched)?.document.title == fallback,
      "Stopping the workspace discards an answer that arrives after cancellation")
  }

  @MainActor
  private static func ideaTitleWorkspace(
    _ store: WorkspaceStore, runtime: ControlledIdeaTitleAgent, preferences: UserDefaults,
    in folder: URL
  ) -> WorkspaceViewModel {
    let model = WorkspaceViewModel(
      store: store, reviewProvider: NoReviewProvider(), agentRuntime: runtime,
      agentPreferences: preferences,
      agentProfileStore: PersonalAgentProfileStore(
        directory: folder.appendingPathComponent(".test-profile")))
    model.setAgentBackgroundEnabled(false)
    return model
  }

  private actor ControlledIdeaTitleAgent: AgentRuntime {
    nonisolated let identifier = "controlled-idea-title-test"
    enum Failure: Error { case offline }

    struct Request {
      let turn: AgentTurn
      let toolCount: Int
    }

    private(set) var requests: [Request] = []
    private var continuation: CheckedContinuation<Result<String, Failure>, Never>?
    var pending: Bool { continuation != nil }

    func run(_ turn: AgentTurn, tools: AgentToolbox) async throws -> String {
      precondition(continuation == nil, "Only one title request should be outstanding in this test")
      requests.append(Request(turn: turn, toolCount: tools.descriptors.count))
      let result = await withCheckedContinuation { continuation = $0 }
      return try result.get()
    }

    func reply(_ result: Result<String, Failure>) {
      let waiting = continuation
      continuation = nil
      waiting?.resume(returning: result)
    }
  }

  @MainActor
  private static func writingAgentFollowsDraftAndCreatesIndependentFile() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let domain = "redraft.test." + UUID().uuidString
    let preferences = UserDefaults(suiteName: domain)!
    defer { preferences.removePersistentDomain(forName: domain) }

    let profiles = PersonalAgentProfileStore(
      directory: folder.appendingPathComponent(".test-profile"))
    let store = try WorkspaceStore(libraryAt: folder)
    let block = DocumentBlock(text: .init(string: "初稿"))
    let original = Article(title: "原稿", blocks: [block, DocumentBlock(text: .init(string: "另一段"))])
    let other = Article(title: "另稿", blocks: [DocumentBlock()])
    try store.insert(other)
    try store.insert(original)
    func open(_ runtime: TestWritingAgent) -> WorkspaceViewModel {
      WorkspaceViewModel(
        store: store, reviewProvider: NoReviewProvider(), agentRuntime: runtime,
        agentDelay: .milliseconds(35), agentPreferences: preferences, agentProfileStore: profiles)
    }
    let runtime = TestWritingAgent()
    let model = open(runtime)
    try expect(!model.state.inspectorVisible, "Writing starts on paper with the assistant folded")
    model.setAgentBackgroundEnabled(false)

    model.sendToAgent("请记住偏好，并写篇新稿", selection: "本句")
    try await untilAgent("首轮没有结束") { model.agent.exchanges.last?.state == .completed }
    let first = model.agent.exchanges[0]
    let draft = AgentDraft(title: "新作", markdown: "新文章正文")
    try expect(
      first.artifacts.contains(.draft(draft)) && first.selection == "本句"
        && first.artifacts.contains(.memory("用短句")) && model.agent.profile?.authorNotes == "",
      "Typed outputs accompany the answer; the author controls long-term memory")
    model.sendToAgent("继续之前的话题")
    try await untilAgent("第二轮没有结束") {
      model.agent.exchanges.last?.state == .completed && model.agent.exchanges.count == 2
    }
    let turns = await runtime.turns
    try expect(
      turns.count == 2 && !turns[0].resume && turns[1].resume
        && turns[0].sessionID == turns[1].sessionID,
      "Open-ended follow-up resumes the same native session")

    model.rememberAgentNote("不存在的偏好")
    model.rememberAgentNote("用短句")
    model.rememberAgentNote("用短句")
    try expect(
      model.agent.profile?.authorNotes == "用短句",
      "Only an actual proposal can become durable; adopting twice is idempotent")
    model.sendToAgent("较慢的任务")
    try await untilAgent("任务没有启动") { await runtime.turns.count == 3 }
    let afterPreference = await runtime.turns.last!
    try expect(
      !afterPreference.resume && afterPreference.instructions.contains("用短句"),
      "Changed profile rebuilds an existing native session to refresh its instructions")
    model.selectArticle(other.id)
    try expect(model.agent.exchanges.isEmpty, "A different paper opens its own thread")
    model.sendToAgent("你知道怎样写吗")
    try await untilAgent("另一稿没有收到回复") { model.agent.exchanges.last?.state == .completed }
    let another = await runtime.turns.last!
    try expect(
      !another.resume && another.sessionID != turns[0].sessionID
        && another.instructions.contains("用短句") && !another.prompt.contains("继续之前的话题"),
      "The same personal assistant shares the author's preference while isolating manuscript histories"
    )
    model.selectArticle(original.id)
    try await untilAgent("原稿任务的回复丢失") {
      model.agent.exchanges.count == 3 && model.agent.exchanges.last?.state == .completed
    }
    let oldID = model.agent.profile!.id
    model.stopAgentWork()

    let replacement = TestWritingAgent(identifier: "second-backend")
    let reopened = open(replacement)
    reopened.selectArticle(original.id)
    try expect(
      reopened.agent.exchanges.count == 3 && reopened.agent.profile?.id == oldID,
      "Reopening preserves a readable transcript, typed artifacts and author identity")
    reopened.sendToAgent("回顾之前的资料")
    try await untilAgent("换后端后无法续谈") {
      reopened.agent.exchanges.last?.state == .completed && reopened.agent.exchanges.count == 4
    }
    let recovery = await replacement.turns.last!
    try expect(
      !recovery.resume && recovery.prompt.contains("继续之前的话题") && recovery.prompt.contains("新文章正文"),
      "A fresh backend receives bounded conversation history and prior artifacts")

    reopened.sendToAgent("失败后重试")
    try await untilAgent("失败没有写回记录") {
      if case .failed = reopened.agent.exchanges.last?.state { true } else { false }
    }
    reopened.retryAgentAction()
    try await untilAgent("重试没有完成") {
      reopened.agent.exchanges.last?.state == .completed && reopened.agent.exchanges.count == 5
    }
    reopened.sendToAgent("取消这次")
    reopened.cancelAgentAction()
    try expect(
      reopened.agent.exchanges.last?.state == .interrupted,
      "Cancelled request is distinct from a completed turn")

    var checkpoints = 0
    reopened.editorCheckpoint = {
      checkpoints += 1
      TestSupport.replaceText(reopened, block.id, "保存前的最后一句")
    }
    reopened.createAgentDraft(draft)
    try await untilAgent("保存独立新稿失败") {
      reopened.currentArticle?.id != original.id && reopened.currentSaveStatus == .saved
    }
    reopened.editorCheckpoint = nil
    let savedID = reopened.currentArticle!.id
    let reloaded = try WorkspaceStore(libraryAt: folder)
    try expect(
      checkpoints == 1
        && reloaded.session(for: original.id)?.document.blocks[0].plainText == "保存前的最后一句"
        && reloaded.session(for: savedID)?.document.blocks[0].plainText == "新文章正文",
      "Both the checkpointed source and generated Markdown survive reopening")
    reopened.selectArticle(original.id)
    reopened.createAgentDraft(draft)
    try expect(
      reopened.currentArticle?.id == savedID && store.sessions.count == 3,
      "Reopening an already saved artifact avoids duplicate files")
    reopened.newArticle()
    reopened.sendToAgent("空稿上的一般问题")
    try await untilAgent("空稿委托没有完成") { reopened.agent.exchanges.last?.state == .completed }
    let generalSession = await replacement.turns.last!.sessionID
    reopened.stopAgentWork()
    let reopenedAgain = open(replacement)
    reopenedAgain.newArticle()
    try expect(
      reopenedAgain.agent.exchanges.last?.request == "空稿上的一般问题",
      "General conversation survives blank sheets with different transient article IDs")
    reopenedAgain.sendToAgent("继续一般问题")
    try await untilAgent("通用线程没有恢复") { reopenedAgain.agent.exchanges.last?.state == .completed }
    let generalFollowup = await replacement.turns.last!
    try expect(
      generalFollowup.sessionID == generalSession && generalFollowup.resume,
      "A fresh blank sheet resumes the general agent session")
    reopenedAgain.stopAgentWork()
  }

  @MainActor
  private static func quietRevisionTracksTheCurrentManuscript() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let domain = UUID().uuidString
    let preferences = UserDefaults(suiteName: domain)!
    defer { preferences.removePersistentDomain(forName: domain) }
    let profiles = PersonalAgentProfileStore(
      directory: folder.appendingPathComponent(".test-profile"))
    var profile = try profiles.load()
    profile.authorNotes = "尽量保留短句"
    try profiles.save(profile)
    let store = try WorkspaceStore(libraryAt: folder)
    let body = DocumentBlock(text: .init(string: "最初的一句话"))
    let source = Article(title: "原稿", blocks: [body, DocumentBlock(text: .init(string: "末尾的另一段"))])
    let other = Article(title: "另一稿", blocks: [DocumentBlock(text: .init(string: "无须修改"))])
    try store.insert(other)
    try store.insert(source)
    let runtime = TestWritingAgent()
    func open(_ store: WorkspaceStore) -> WorkspaceViewModel {
      WorkspaceViewModel(
        store: store, reviewProvider: NoReviewProvider(), agentRuntime: runtime,
        agentDelay: .milliseconds(45), agentPreferences: preferences, agentProfileStore: profiles)
    }
    let model = open(store)
    model.newArticle()
    try await Task.sleep(for: .milliseconds(120))
    let emptyCount = await runtime.revisionTurns.count
    try expect(
      emptyCount == 0 && model.manuscriptRevision == nil, "An empty paper never dispatches work")
    model.selectArticle(source.id)
    model.composingInEditor = true
    TestSupport.replaceText(model, body.id, "草")
    TestSupport.replaceText(model, body.id, "仍在组字")
    try await Task.sleep(for: .milliseconds(120))
    let composingCount = await runtime.revisionTurns.count
    try expect(
      composingCount == 0 && model.manuscriptRevision == nil,
      "Committed snapshots wait for the IME to finish")
    model.composingInEditor = false
    TestSupport.replaceText(model, body.id, "含含重复的第一段")
    try await untilAgent("整稿修订没有完成") { model.manuscriptRevision != nil }
    let first = model.manuscriptRevision!
    let firstTurn = await runtime.revisionTurns.first!
    let seen = await runtime.inspected
    try expect(
      seen == [["含含重复的第一段", "末尾的另一段"]] && !firstTurn.resume
        && firstTurn.instructions.contains(profile.authorNotes),
      "A single debounced turn reads the full latest manuscript with its author's preferences")
    try expect(
      first.sourceArticleID == source.id
        && first.sourceRevisionID == model.currentArticle?.document.revisionID
        && first.article.id == first.id && first.id != source.id && first.article.source == .ai
        && model.currentArticle?.blocks.first?.plainText == "含含重复的第一段"
        && first.article.blocks.first?.plainText == "经修订的首段" && !first.summary.isEmpty
        && first.corrections.count == 1
        && model.agent.exchanges.isEmpty && !model.state.inspectorVisible,
      "A silent proposal preserves its revision and never writes into the source or conversation")
    TestSupport.replaceText(model, body.id, "迟到的一段")
    try expect(
      model.manuscriptRevision == nil,
      "Changing the revision withdraws the old candidate immediately")
    try await untilAgent("迟到的后台任务没有启动") { await runtime.inspected.last?.first == "迟到的一段" }
    model.selectArticle(other.id)
    try await untilAgent("另一篇没有检查") { await runtime.inspected.last?.first == "无须修改" }
    let archive = WritingConversationStore(library: store.libraryLocation)
    try await untilAgent("空修订没有持久化") {
      (try? archive.loadRevision(articleID: other.id, profileID: profile.id))?.revision.corrections
        .isEmpty == true
    }
    try expect(
      model.manuscriptRevision?.summary.isEmpty == false
        && model.manuscriptRevision?.corrections.isEmpty == true
        && model.manuscriptRevision?.article.blocks == other.blocks,
      "An unchanged paper still has a completed content summary")
    let otherTurn = await runtime.revisionTurns.last!
    try expect(
      otherTurn.sessionID != firstTurn.sessionID && !otherTurn.resume,
      "Separate manuscripts have separate native revision sessions")
    try await Task.sleep(for: .milliseconds(130))
    let afterLateReply = try archive.loadRevision(articleID: source.id, profileID: profile.id)
    try expect(
      afterLateReply?.sourceRevisionID == first.sourceRevisionID
        && model.manuscriptRevision?.sourceArticleID != source.id,
      "A late completion after switching cannot replace either article's proposal")
    let beforeRestart = await runtime.revisionTurns.count
    model.selectArticle(source.id)
    try await untilAgent("切回后没有重读取消的修订") { await runtime.revisionTurns.count > beforeRestart }
    TestSupport.replaceText(model, body.id, "最新版的一段")
    try await untilAgent("更新后的修订没有完成") {
      model.manuscriptRevision?.sourceRevisionID == model.currentArticle?.document.revisionID
    }
    let latest = model.manuscriptRevision!
    let resumed = await runtime.revisionTurns.last!
    let reread = await runtime.inspected.last
    try expect(
      resumed.resume && resumed.sessionID == firstTurn.sessionID && reread == ["最新版的一段", "末尾的另一段"],
      "A revision resumes its own session and reads even the paragraphs that did not change")
    try await Task.sleep(for: .milliseconds(130))
    try expect(
      model.manuscriptRevision == latest,
      "Late responses for this paper's earlier revisions cannot supersede the latest candidate")
    model.sendToAgent("校对之外另谈一件事")
    try await untilAgent("手动会话没有完成") { model.agent.exchanges.last?.state == .completed }
    let chat = await runtime.turns.first!
    try expect(
      chat.sessionID != resumed.sessionID && chat.storage != resumed.storage,
      "Chats are isolated from the private revision session")
    try store.flush()
    model.stopAgentWork()
    let oldCount = await runtime.revisionTurns.count
    let disk = try WorkspaceStore(libraryAt: folder)
    let again = open(disk)
    again.selectArticle(source.id)
    try await untilAgent("重开时未恢复本版修订") { again.manuscriptRevision?.id == latest.id }
    try expect(
      again.manuscriptRevision == latest,
      "The same proposal restores its exact generated document and revision identity")
    again.selectArticle(other.id)
    try await Task.sleep(for: .milliseconds(110))
    again.selectArticle(source.id)
    try await untilAgent("切回时未恢复修订") { again.manuscriptRevision?.id == latest.id }
    again.saveManuscriptRevision(again.manuscriptRevision!)
    try expect(
      again.currentArticle?.id == source.id && again.isSavedManuscriptRevision(latest)
        && disk.session(for: latest.id)?.document.blocks.first?.plainText == "经修订的首段",
      "First save keeps the source selected and persists a separate document")
    again.saveManuscriptRevision(again.manuscriptRevision!)
    try await Task.sleep(for: .milliseconds(110))
    let newCount = await runtime.revisionTurns.count
    try expect(
      again.currentArticle?.id == latest.id && again.manuscriptRevision == nil
        && oldCount == newCount,
      "Completed revisions and untouched copies do not trigger duplicate or recursive agent runs")
    again.stopAgentWork()
  }

  @MainActor
  private static func recoversWritingJournalAndKeepsUnreadableArchive() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try WorkspaceStore(libraryAt: root)
    let profileStore = PersonalAgentProfileStore(directory: root.appendingPathComponent(".profile"))
    let id = try profileStore.load().id
    let disk = WritingConversationStore(library: store.libraryLocation)
    var journal = WritingConversation()
    journal.exchanges = [WritingExchange(request: "上次执行未结束", selection: nil)]
    try disk.save(journal, thread: "general", profile: id)
    let runtime = TestWritingAgent()
    let first = WorkspaceViewModel(
      store: store, reviewProvider: NoReviewProvider(), agentRuntime: runtime,
      agentProfileStore: profileStore)
    try expect(
      first.agent.exchanges.first?.state == .interrupted,
      "A journal left running by a terminated process reopens as interrupted")
    first.retryAgentAction()
    try await untilAgent("上次中断的委托没有恢复") { first.agent.exchanges.first?.state == .completed }
    first.sendToAgent("原生会话遗失")
    try await untilAgent("丢失原生历史后未能恢复") {
      first.agent.exchanges.last?.state == .completed && first.agent.exchanges.count == 2
    }
    let native = await runtime.turns
    try expect(
      native.count == 3 && native[1].resume && !native[2].resume
        && native[2].prompt.contains("上次执行未结束"),
      "Only confirmed session loss can automatically rehydrate into a new runtime session")
    first.stopAgentWork()

    let archive = try disk.root(for: id).appendingPathComponent("general.json")
    let invalid = Data("unreadable history".utf8)
    try invalid.write(to: archive, options: .atomic)
    let second = WorkspaceViewModel(
      store: store, reviewProvider: NoReviewProvider(), agentRuntime: runtime,
      agentProfileStore: profileStore)
    try expect(
      second.agent.historyError != nil && !second.sendToAgent("继续写"),
      "An unreadable journal retains the unsent request for the user")
    let unchanged = try Data(contentsOf: archive)
    try expect(
      unchanged == invalid, "Never replace an unreadable author archive with an empty thread")
    second.stopAgentWork()
  }

  @MainActor
  private static func untilAgent(_ failure: String, _ ready: () async -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !(await ready()), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    let passed = await ready()
    try expect(passed, failure)
  }

  private actor TestWritingAgent: AgentRuntime {
    nonisolated let identifier: String
    private(set) var inspected: [[String]] = []
    private(set) var revisionTurns: [AgentTurn] = []
    private(set) var turns: [AgentTurn] = []
    private var failedOnce = false
    init(identifier: String = "test-writing") { self.identifier = identifier }
    func run(_ turn: AgentTurn, tools: AgentToolbox) async throws -> String {
      if tools.descriptors.contains(where: { $0.name == "propose_revision" }) {
        var all: [[String: Any]] = []
        var cursor: Int? = 0
        while let page = cursor {
          let text = try await tools.call(
            "read_manuscript", arguments: ["cursor": .number(Double(page))])
          let data = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
          all += data["blocks"] as! [[String: Any]]
          cursor = data["next_cursor"] as? Int
        }
        let texts = all.compactMap { $0["text"] as? String }
        let changes: [AgentJSON]
        if texts.first == "无须修改" {
          changes = []
        } else {
          changes = [
            .object([
              "block_id": .string(all[0]["block_id"] as! String),
              "quote": .string(texts[0]), "replacement": .string("经修订的首段"),
            ])
          ]
        }
        _ = try await tools.call(
          "propose_revision",
          arguments: ["summary": .string("核对全文并整理首段。"), "corrections": .array(changes)])
        inspected.append(texts)
        revisionTurns.append(turn)
        if texts.first == "迟到的一段" {
          // Simulate a provider that finishes successfully despite cancellation.
          await withCheckedContinuation { continuation in
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.12) { continuation.resume() }
          }
        }
        return "全文已复核。"
      }
      turns.append(turn)
      if turn.resume && turn.prompt.hasSuffix("原生会话遗失") { throw AgentRuntimeError.sessionMissing }
      if turn.prompt.hasSuffix("请记住偏好，并写篇新稿") {
        _ = try await tools.call(
          "propose_draft", arguments: ["title": .string("新作"), "markdown": .string("新文章正文")])
        _ = try await tools.call("propose_memory", arguments: ["text": .string("用短句")])
      } else if turn.prompt.hasSuffix("失败后重试"), !failedOnce {
        failedOnce = true
        throw TestFailure(message: "测试故障")
      } else if turn.prompt.hasSuffix("较慢的任务") {
        try await Task.sleep(for: .milliseconds(90))
      }
      return "本轮已答。"
    }
  }

  @MainActor
  private static func proofreadingFollowsCurrentDraft() async throws {
    let prior = Article(title: "旧稿", blocks: [DocumentBlock(text: .init(string: "旧稿独有。"))])
    let fresh = Article(title: "新稿", blocks: [DocumentBlock()])
    let model = try WorkspaceViewModel(
      source: TestSupport.Source(
        seed: WorkspaceSeed(
          articles: [prior, fresh].map {
            ArticleSeed(document: $0)
          })),
      reviewProvider: NoReviewProvider(), proofreadingProvider: DelayedProofreader(),
      proofreadingDelay: .milliseconds(5))
    try await awaitProofreading("Old draft never started reading", model, status: .checking)
    model.selectArticle(fresh.id)
    try expect(
      model.proofreadingStatus == .waitingForText, "Switching clears the old draft's reading")
    let blockID = fresh.blocks[0].id
    TestSupport.replaceText(model, blockID, "新稿独有。")
    try expect(!model.isEditorLocked, "The author can keep writing while the text is checked")
    try await awaitProofreading("Fresh draft never finished reading", model, status: .upToDate)
    guard let suggestion = model.proofreadingSuggestions.first else {
      throw PaperTestFailure(message: "Fresh suggestion missing")
    }
    try expect(
      suggestion.blockID == blockID && model.proofreadingSuggestions.count == 1,
      "A superseded asynchronous result must not appear in another article")

    var requested: [ProofreadingEdit] = []
    let observation = model.proofreadingEditRequested.sink { requested.append($0) }
    defer { observation.cancel() }
    model.composingInEditor = true
    model.applyProofreadingSuggestion(suggestion)
    try expect(requested.isEmpty, "Active IME blocks applying a suggestion")
    model.composingInEditor = false
    model.applyProofreadingSuggestion(suggestion)
    guard let edit = requested.last else {
      throw PaperTestFailure(message: "A current suggestion must be sent to the editor")
    }
    try expect(
      edit.articleID == fresh.id && edit.paragraph == "新稿独有。"
        && model.currentArticle?.blocks[0].plainText == edit.paragraph,
      "Only the editor transaction can modify the document, after an explicit apply")
    model.proofreadingEditFinished(edit, applied: false)
    TestSupport.replaceText(model, blockID, "作者改了这句话。")
    try expect(
      model.proofreadingSuggestions.isEmpty, "An edited paragraph invalidates its suggestions")
    model.applyProofreadingSuggestion(suggestion)
    try expect(requested.count == 1, "The stale suggestion cannot mutate current text")
    try await awaitProofreading("Edited draft never finished reading", model, status: .upToDate)
    guard let refreshed = model.proofreadingSuggestions.first else {
      throw PaperTestFailure(message: "Updated suggestion missing")
    }
    model.dismissProofreadingSuggestion(refreshed)
    try expect(
      model.proofreadingSuggestions.isEmpty
        && model.currentArticle?.blocks[0].plainText == "作者改了这句话。",
      "Ignoring a suggestion leaves the original unchanged")
  }

  @MainActor
  private static func awaitProofreading(
    _ message: String, _ model: WorkspaceViewModel, status: ProofreadingStatus
  ) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(5))
    while model.proofreadingStatus != status, clock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try expect(model.proofreadingStatus == status, message)
  }

  private struct DelayedProofreader: ProofreadingProviding {
    func suggestions(for paragraphs: [ProofreadingParagraph]) async throws -> ProofreadingResult {
      // Deliberately return a reply even if the enclosing task is cancelled.
      try? await Task.sleep(for: .milliseconds(45))
      return ProofreadingResult(
        source: .localRules,
        suggestions: paragraphs.map {
          ProofreadingSuggestion(
            blockID: $0.id, original: $0.text, replacement: "这是校对后的句子。", reason: "测试建议")
        })
    }
  }

  @MainActor
  private static func articleSelectionAndDeletion() throws {
    let model = try TestSupport.demoModel()
    let original = model.currentArticle!
    model.selectBlock(original.blocks[0].id)
    model.showSheet(.customMark)
    model.state.customInstruction = "旧文章的标记"
    model.selectArticle(model.articles[1].id)
    try expect(
      model.state.selectedBlockID == nil && model.state.sheet == nil,
      "Changing articles must clear selection and presented edits")
    try expect(model.state.customInstruction.isEmpty, "Sheet drafts must not leak across articles")
    try expect(
      !model.commitEditorBlocks(
        [DocumentBlock()], articleID: original.id, basedOn: original.document.revisionID),
      "A late change from the old page must be rejected")
    try expect(
      model.articles[0].blocks[0].text == original.blocks[0].text,
      "A stale editor callback must not mutate another article")
    model.state.sidebarVisible = true
    model.state.inspectorVisible = true
    model.newArticle()
    let created = model.currentArticle!.id
    try expect(
      model.currentArticle?.title == "" && model.currentArticle?.displayTitle == "未命名文章"
        && model.state.selectedBlockID == model.currentArticle?.blocks.first?.id,
      "A new article must start in its empty body and use a fallback name only for display")
    try expect(
      !model.state.inspectorVisible && model.state.sidebarVisible && !model.canRequestAnnotations,
      "Starting a blank draft preserves the visible document list and closes review")
    model.state.articleQuery = "未命名"
    try expect(
      !model.filteredArticles.contains { $0.id == created }, "Blank paper stays out of the library")
    let firstLine = "正在写的文章"
    TestSupport.replaceText(model, model.currentArticle!.blocks[0].id, firstLine)
    model.state.articleQuery = firstLine
    try expect(
      model.filteredArticles.contains { $0.id == created && $0.displayTitle == firstLine },
      "Untitled drafts appear as soon as the author writes and can be found by their first line")
    model.renameArticle("新的文章")
    try expect(model.currentArticle?.title == "新的文章", "New articles must accept edits")
    model.deleteArticle(created)
    try expect(
      model.currentArticle != nil && model.currentArticle?.id != created
        && model.state.selectedBlockID == nil,
      "Deleting the selected article must leave a valid selection")
  }

  @MainActor
  private static func unicodeSelectionAndMarking() throws {
    let block = DocumentBlock(text: RichTextContent(string: "写👩🏽‍💻稿"))
    let article = Article(title: "", blocks: [block])
    let model = try TestSupport.model(articles: [article])
    let valid = NSRange(location: 1, length: "👩🏽‍💻".utf16.count)
    model.updateSelection(blockID: block.id, range: valid)
    model.updateSelection(blockID: block.id, range: NSRange(location: 2, length: 1))
    try expect(model.state.selectedRange == valid, "Selections cannot split composed characters")
    try expect(
      model.agentExcerpt?.hasSuffix("👩🏽‍💻") == true
        && model.agentExcerpt?.contains(article.revisionID.uuidString) == true
        && model.agentExcerpt?.contains("写👩🏽‍💻稿") == false,
      "An explicit Agent excerpt contains exactly the selected text and identifies its source revision"
    )
    model.markSelection(instruction: "更具体")
    try expect(model.currentArticle?.marks[block.id] == "更具体", "Marking uses the selected block")
    model.unmarkBlock(block.id)
    try expect(model.markedCount == 0, "Unmarking must update the same source of truth")
    model.markSelection(instruction: "更简洁")
    TestSupport.edit(model) { $0 = [DocumentBlock()] }
    try expect(
      model.markedCount == 0 && model.state.selectedBlockID == nil,
      "Deleting a block must remove its marks and selection")
    try expect(
      model.currentArticle?.blocks.count == 1,
      "Deleting the last block must preserve an editable blank paragraph")
  }

  @MainActor
  private static func reviewDecisions() throws {
    let model = try TestSupport.demoModel()
    model.selectArticle(model.articles.first(where: { $0.phase == .ready })!.id)
    let source = model.currentArticle!.blocks
    model.enterReview()
    try expect(
      model.state.section == .articles && model.state.inspectorTab == .annotations
        && model.state.inspectorVisible && model.currentArticle?.blocks == source,
      "Reading must open the annotations beside the original article")
    let changes = model.currentArticle!.changes
    model.decide(.accept, changeID: changes[0].id)
    model.decide(.keep, changeID: changes[1].id)
    model.decide(.rewrite, changeID: changes[2].id)
    try expect(
      model.state.sheet == .rewrite && model.state.rewriteText == changes[2].after,
      "Rewrite must open with the current suggestion")
    model.state.rewriteText = "这是我自己的表达。"
    model.state.rewriteReason = "更符合我的语气"
    model.submitRewrite()
    try expect(model.unresolvedCount == 0, "All three review choices must resolve a change")
    try expect(
      model.currentArticle?.blocks == source && model.currentArticle?.rounds.isEmpty == true,
      "Choosing or rewriting a suggestion must leave the active draft unchanged")
    model.completeReview()
    try expect(
      !model.state.inspectorVisible && !model.isEditorLocked,
      "Completing review must unlock writing")
    let round = model.currentArticle!.rounds.last!
    try expect(
      round.source.blocks == source && round.result.blocks == model.currentArticle?.blocks
        && round.result.blocks[0].plainText == changes[0].after
        && round.result.blocks[1] == source[1]
        && round.result.blocks[2].plainText == "这是我自己的表达。",
      "The final draft and its trajectory must record the selected, kept and rewritten text")
    try expect(
      model.examples.contains { $0.after == "这是我自己的表达。" && $0.decision == .rewrite },
      "The chosen expression must appear in examples")
  }

  @MainActor
  private static func partialAndBulkAdoption() throws {
    for acceptRemaining in [false, true] {
      let model = try TestSupport.demoModel()
      model.selectArticle(model.articles.first(where: { $0.phase == .ready })!.id)
      let changes = model.currentArticle!.changes
      model.showAnnotations(for: changes[1].blockID)
      try expect(
        model.currentChange?.id == changes[1].id && model.selectedBlock?.id == changes[1].blockID,
        "A paragraph annotation must target its own suggestion")
      model.decide(.keep)
      model.decide(.accept, changeID: changes[0].id)
      model.completeReview(acceptRemaining: acceptRemaining)
      let round = model.currentArticle!.rounds.last!
      try expect(
        round.result.blocks[0].plainText == changes[0].after
          && round.result.blocks[1].plainText == changes[1].before
          && round.result.blocks[2].plainText
            == (acceptRemaining ? changes[2].after : changes[2].before),
        "Finishing a round must preserve explicit decisions and apply only the requested defaults")
    }
  }

  @MainActor
  private static func examplesAndSnapshots() throws {
    let model = try TestSupport.demoModel()
    let diary = model.articles.first { $0.title == "写日记的第一百天" }!
    let originalDiary = diary.versions[0].blocks
    let styledDiary = diary.versions[1].blocks
    try expect(
      originalDiary.map(\.plainText) == styledDiary.map(\.plainText)
        && originalDiary != styledDiary,
      "The diary must demonstrate formatting-only history without inventing text changes")
    model.state.exampleFilter = .rewrite
    model.state.exampleQuery = "受潮"
    try expect(
      model.filteredExamples.count == 1 && model.filteredExamples[0].decision == .rewrite,
      "Example search and decision filter must combine")
    let example = model.filteredExamples[0]
    model.selectExample(example.id)
    try expect(
      model.state.selectedArticleID == example.articleID && model.state.section == .articles,
      "An example must navigate back to its source article")
    try expect(
      model.selectedBlock?.plainText.contains(example.after) == true
        && model.state.inspectorTab == .provenance && model.state.inspectorVisible,
      "An example must select its matching source block and open provenance")
  }

  @MainActor
  private static func sheetActionsStayScoped() throws {
    let model = try TestSupport.demoModel()
    model.showSheet(.customMark)
    try expect(model.state.sheet == nil, "A custom mark needs a selected content block")
    model.selectBlock(model.currentArticle!.blocks[0].id)
    model.showSheet(.customMark)
    model.state.customInstruction = "更具体"
    model.dismissSheet()
    let count = model.markedCount
    model.submitCustomMark()
    try expect(model.markedCount == count, "A dismissed sheet cannot submit a stale custom mark")

    model.selectArticle(model.articles.first { $0.phase == .ready }!.id)
    model.enterReview()
    let first = model.currentChange!
    let other = model.currentArticle!.changes[1]
    try expect(
      model.state.selectedBlockID == first.blockID,
      "Entering review must keep the current change and source block in sync")
    model.decide(.rewrite)
    model.state.rewriteText = " \n "
    model.submitRewrite()
    try expect(
      model.state.sheet == .rewrite && model.currentChange?.decision == nil,
      "Blank rewrites cannot resolve a change or dismiss the editor")
    model.selectChange(other.id)
    model.decide(.accept, changeID: other.id)
    try expect(
      model.state.selectedChangeID == first.id
        && model.currentArticle?.changes.first { $0.id == other.id }?.decision == nil,
      "An open sheet must not retarget its pending rewrite behind the modal")
    model.dismissSheet()
    model.state.rewriteText = "迟到的提交"
    model.submitRewrite()
    try expect(model.currentChange?.decision == nil, "Dismissed rewrite submissions are ignored")
    model.showSheet(.customMark)
    try expect(model.state.sheet == nil, "Locked review content cannot open a mark sheet")
  }

  @MainActor
  private static func mixedContentDecisionsStayIndependent() async throws {
    let model = try TestSupport.demoModel()
    let article = model.currentArticle!
    let changes = try await DemoReviewProvider(delay: .zero).changes(
      for: ReviewRequest(article: article.document))
    let table = article.blocks.first { $0.kind == .table }!
    let tableChanges = changes.filter { $0.blockID == table.id }
    for change in tableChanges {
      if let before = change.beforeBlock?.table, let after = change.afterBlock?.table {
        try expect(
          after.rowIDs.count == after.rows.count && after.columnIDs.count == after.columnCount,
          "Table preview structures must preserve a valid identity for every cell")
        if change.kind == .text {
          try expect(
            before.rowIDs == after.rowIDs && before.columnIDs == after.columnIDs,
            "Cell text changes must preserve row and column identity")
        }
      }
    }
    try expect(
      tableChanges.filter { $0.kind == .text }.count == 2
        && tableChanges.filter { $0.kind == .tableColumn }.count == 1
        && tableChanges.filter { $0.kind == .tableRow }.count == 1,
      "Cell text, column removal, and row insertion need independent review decisions")
    let image = article.blocks.first { $0.kind == .image }!
    try expect(
      changes.filter { $0.blockID == image.id }.count == 2,
      "Replacing a picture and rewriting its caption are separate choices")
    let reviewModel = try WorkspaceViewModel(
      source: TestSupport.Source(
        seed: WorkspaceSeed(articles: [
          ArticleSeed(
            document: article.document,
            review: ReviewBatch(
              articleID: article.id, baseRevisionID: article.document.revisionID, changes: changes))
        ])), reviewProvider: NoReviewProvider())
    reviewModel.enterReview()
    let column = tableChanges.first { $0.kind == .tableColumn }!
    let row = tableChanges.first { $0.kind == .tableRow }!
    reviewModel.decide(.rewrite, changeID: column.id)
    try expect(reviewModel.state.sheet == nil, "Structural changes do not offer text rewriting")
    reviewModel.decide(.keep, changeID: column.id)
    reviewModel.decide(.accept, changeID: row.id)
    try expect(
      reviewModel.currentArticle?.changes.first { $0.id == column.id }?.decision == .keep
        && reviewModel.currentArticle?.changes.first { $0.id == row.id }?.decision == .accept,
      "Keeping a column must not undo the choice to accept a new row")
    reviewModel.completeReview(acceptRemaining: true)
    let finalTable = reviewModel.currentArticle!.blocks.first { $0.id == table.id }!.table!
    try expect(
      finalTable.rows.count == table.table!.rows.count + 1
        && finalTable.columnIDs == table.table!.columnIDs
        && finalTable.rows[1][3] == "长得很慢" && finalTable.rows[2][3] == "每天浇水",
      "Applying the batch must compose cell and row edits while preserving the kept column")
    let imageExample = reviewModel.examples.first { $0.blockID == image.id }!
    reviewModel.selectExample(imageExample.id)
    try expect(
      reviewModel.state.selectedBlockID == image.id,
      "Image examples must navigate by stable block identity, even without matching text")
  }

  @MainActor
  private static func cancellationIsArticleScoped() async throws {
    let model = try TestSupport.demoModel()
    let first = model.articles[0].id
    let second = model.articles[1].id
    model.beginReview()
    model.selectArticle(second)
    model.beginReview()
    model.cancelReview()
    try await Task.sleep(for: .milliseconds(1300))
    try expect(
      model.articles.first { $0.id == first }?.phase == .ready,
      "Switching articles must preserve the first article's request")
    try expect(
      model.articles.first { $0.id == second }?.phase == .idle,
      "Cancelling must affect only the selected article")
    try expect(
      model.state.notice == "已取消本轮批注",
      "A background completion must not replace another article's notice")
    model.beginReview()
    model.deleteArticle(second)
    try await Task.sleep(for: .milliseconds(1300))
    try expect(
      !model.articles.contains { $0.id == second },
      "A deleted article must not reappear when its pending request ends")
    model.selectArticle(first)
    model.enterReview()
    let source = model.currentArticle!.document
    model.decide(.accept)
    model.cancelReview()
    try expect(
      !model.isEditorLocked && !model.state.inspectorVisible
        && model.currentArticle?.document == source
        && model.currentArticle?.rounds.isEmpty == true,
      "Returning to the original from a ready batch must leave staged changes unapplied")
  }

  @MainActor
  private static func writingThroughAdoption() async throws {
    let model = try TestSupport.demoModel()
    model.newArticle()
    let paragraph = model.selectedBlock!
    let draft = "院子里的薄荷长得非常非常慢。"
    let adopted = "院子里的薄荷长得非常慢。"
    TestSupport.replaceText(model, paragraph.id, draft)
    try expect(
      model.canRequestAnnotations && model.markedCount == 0 && !model.state.inspectorVisible,
      "A writer can request annotations directly after ordinary typing")
    model.beginReview()
    for _ in 0..<100 where model.currentArticle?.phase == .running {
      try await Task.sleep(for: .milliseconds(5))
    }
    try expect(
      model.currentArticle?.phase == .ready && !model.state.inspectorVisible
        && model.selectedBlock?.plainText == draft,
      "The demo response must keep the original text and not open a pane automatically")
    model.showAnnotations(for: paragraph.id)
    try expect(
      model.currentChange?.after == adopted && model.currentChange?.explanation.isEmpty == false,
      "Opening the paragraph note must present a suggestion and its explanation")
    model.completeReview(acceptRemaining: true)
    model.showProvenance()
    try expect(
      model.state.inspectorTab == .provenance && model.selectedBlock?.plainText == adopted
        && model.currentArticle?.rounds.last?.source.blocks.first?.plainText == draft
        && model.currentArticle?.rounds.last?.changes.first?.blockID == paragraph.id,
      "The adopted draft must retain a paragraph-linked record of the original and AI suggestion")
  }

  @MainActor
  private static func unknownTextDoesNotInventSuggestions() async throws {
    let model = try TestSupport.demoModel()
    model.newArticle()
    let block = model.currentArticle!.blocks[0]
    TestSupport.replaceText(model, block.id, "今天去看海。")
    model.markBlock(block.id, instruction: "更简洁")
    model.beginReview()
    try await Task.sleep(for: .milliseconds(1300))
    try expect(
      model.currentArticle?.phase == .idle && model.currentArticle?.changes.isEmpty == true
        && model.canRequestAnnotations && model.notice == "本轮暂无批注",
      "Unknown text must not receive fabricated service results")
    try expect(model.markedCount == 1, "Unmatched previews must preserve the user's marks")
  }

  @MainActor
  private static func injectedSourcesAndSharedOwnership() throws {
    let empty = try WorkspaceViewModel(
      source: EmptyWorkspaceContentSource(), reviewProvider: NoReviewProvider())
    try expect(
      empty.articles.isEmpty && empty.currentArticle == nil,
      "An empty source must never silently load demo articles")
    empty.newArticle()
    try expect(
      empty.articles.count == 1 && empty.currentArticle?.blocks.first?.plainText == "",
      "Creating a document must use the Core model, not sample content")

    let original = Article(
      title: "共享文档", blocks: [DocumentBlock(text: RichTextContent(string: "初稿"))])
    let store = try WorkspaceStore(seed: WorkspaceSeed(articles: [ArticleSeed(document: original)]))
    let first = WorkspaceViewModel(store: store, reviewProvider: NoReviewProvider())
    let second = WorkspaceViewModel(store: store, reviewProvider: NoReviewProvider())
    var secondNotifications = 0
    let subscription = second.objectWillChange.sink { secondNotifications += 1 }
    defer { subscription.cancel() }
    first.state.inspectorVisible = true
    let snapshot = store.session(for: original.id)!.saveVersion(title: "初稿")
    let initialRevision = original.revisionID
    first.renameArticle("修改后的标题")
    TestSupport.replaceText(first, original.blocks[0].id, "新的正文")
    try expect(
      second.currentArticle?.title == "修改后的标题"
        && second.currentArticle?.blocks.first?.plainText == "新的正文",
      "Two view models must project the same canonical document")
    try expect(
      second.currentArticle?.document.revisionID != initialRevision && secondNotifications > 0,
      "Session edits must publish a new revision to every subscribed window")
    try expect(
      second.state.inspectorVisible == false,
      "Sharing documents must not share window-local UI state")
    try expect(
      snapshot.blocks.first?.plainText == "初稿"
        && second.currentArticle?.versions.last?.blocks.first?.plainText == "初稿",
      "Saved snapshots are immutable historical values, not another writable current document")
    var detached = second.currentArticle!.document
    detached.title = "不能写穿投影"
    try expect(
      first.currentArticle?.title == "修改后的标题",
      "Mutating a detached snapshot must not bypass the session")
    first.deleteArticle(original.id)
    try expect(
      second.articles.isEmpty && second.currentArticle == nil,
      "Deleting a shared article must invalidate every derived view")
  }

  @MainActor
  private static func documentEditsAcrossWindows() throws {
    let first = DocumentBlock(text: RichTextContent(string: "薄荷"))
    let second = DocumentBlock(text: RichTextContent(string: "罗勒"))
    let image = DocumentBlock(image: ImageContent(caption: "阳台"))
    let article = Article(
      title: "香草", blocks: [first, second, image], marks: [second.id: "写具体些"])
    let store = try WorkspaceStore(seed: WorkspaceSeed(articles: [ArticleSeed(document: article)]))
    let writer = WorkspaceViewModel(store: store, reviewProvider: NoReviewProvider())
    let peer = WorkspaceViewModel(store: store, reviewProvider: NoReviewProvider())
    let before = writer.currentArticle!.document
    TestSupport.edit(peer) { $0[2].image?.caption = "清晨的阳台" }
    let merged = DocumentBlock(id: first.id, text: RichTextContent(string: "薄荷和罗勒"))
    try expect(
      !writer.commitEditorBlocks(
        [merged, image], articleID: before.id, basedOn: before.revisionID),
      "Stale whole-page input cannot overwrite another window's photo change")
    let latest = writer.currentArticle!.document
    let updatedImage = latest.blocks[2]
    try expect(
      writer.commitEditorBlocks(
        [merged, updatedImage], articleID: latest.id, basedOn: latest.revisionID)
        && peer.currentArticle?.marks[second.id] == nil
        && peer.currentArticle?.blocks.last?.image?.caption == "清晨的阳台",
      "A fresh transaction replaces the page once and removes only missing block marks")
    let joined = writer.currentArticle!.document
    try expect(
      writer.commitEditorBlocks(
        [first, second, updatedImage], articleID: joined.id, basedOn: joined.revisionID)
        && peer.currentArticle?.marks[second.id] == "写具体些",
      "Undo restores a surviving block's scope by ID")
  }

  @MainActor
  private static func sharedReviewLifecycle() async throws {
    let source = DemoWorkspaceContentSource().load()
    let store = try WorkspaceStore(seed: source)
    let first = WorkspaceViewModel(
      store: store, reviewProvider: DemoReviewProvider(delay: .seconds(10)))
    let second = WorkspaceViewModel(store: store, reviewProvider: NoReviewProvider())
    first.beginReview()
    try expect(
      second.currentArticle?.phase == .running && second.isEditorLocked,
      "Review workflow state must belong to the shared article session")
    second.cancelReview()
    try expect(
      first.currentArticle?.phase == .idle && !first.isEditorLocked,
      "A second consumer must cancel the same request, not a separate view-model task")
    try await Task.sleep(for: .milliseconds(10))
    try expect(
      first.currentArticle?.changes.isEmpty == true,
      "Cancelled work must not republish suggestions")
  }

  @MainActor
  private static func sharedReferencesStayValid() throws {
    let paragraph = DocumentBlock(text: RichTextContent(string: "原来的较长正文"))
    let image = DocumentBlock(image: ImageContent(altText: "原来的描述"))
    let article = Article(title: "引用校正", blocks: [paragraph, image])
    let store = try WorkspaceStore(seed: WorkspaceSeed(articles: [ArticleSeed(document: article)]))
    let first = WorkspaceViewModel(store: store, reviewProvider: NoReviewProvider())
    let second = WorkspaceViewModel(store: store, reviewProvider: NoReviewProvider())
    second.selectBlock(image.id)
    second.showSheet(.customMark)
    TestSupport.edit(first) { $0.removeAll { $0.id == image.id } }
    try expect(
      second.state.selectedBlockID == nil && second.state.sheet == nil,
      "Removing a shared block must close editors targeting that block")
    second.updateSelection(blockID: paragraph.id, range: NSRange(location: 2, length: 4))
    TestSupport.replaceText(first, paragraph.id, "短")
    try expect(
      second.state.selectedRange == NSRange(location: 1, length: 0),
      "External text changes must repair a now-invalid local selection")
    second.showSheet(.customMark)
    first.deleteArticle(article.id)
    try expect(
      second.state.selectedArticleID == nil && second.state.selectedBlockID == nil
        && second.state.sheet == nil && !second.state.inspectorVisible,
      "Removing an article must reconcile selection and sheets in all consumers")

    let reviewStore = try WorkspaceStore(seed: DemoWorkspaceContentSource().load())
    let reviewer = WorkspaceViewModel(store: reviewStore, reviewProvider: NoReviewProvider())
    let peer = WorkspaceViewModel(store: reviewStore, reviewProvider: NoReviewProvider())
    let ready = reviewer.articles.first { $0.phase == .ready }!
    reviewer.selectArticle(ready.id)
    peer.selectArticle(ready.id)
    reviewer.enterReview()
    peer.enterReview()
    peer.startRewrite()
    reviewer.completeReview(acceptRemaining: true)
    try expect(
      !peer.state.inspectorVisible && peer.state.sheet == nil && !peer.isEditorLocked
        && peer.state.selectedChangeID == nil && peer.state.rewriteText.isEmpty
        && peer.currentArticle?.rounds.count == 1
        && peer.currentArticle?.blocks == reviewer.currentArticle?.blocks,
      "Finishing a shared review must dismiss another window's obsolete rewrite draft")
  }

  @MainActor
  private static func injectedReviewResultsAndFailures() async throws {
    let block = DocumentBlock(text: RichTextContent(string: "独立的测试输入"))
    let document = Article(title: "接口测试", blocks: [block])
    let source = TestSupport.Source(
      seed: WorkspaceSeed(articles: [ArticleSeed(document: document)]))
    let model = try WorkspaceViewModel(source: source, reviewProvider: InjectedReviewProvider())
    model.beginReview()
    for _ in 0..<100 where model.currentArticle?.phase == .running {
      try await Task.sleep(for: .milliseconds(2))
    }
    try expect(
      model.currentChange == nil && !model.state.inspectorVisible
        && model.currentArticle?.document == document
        && model.currentArticle?.changes.first?.after == "注入接口的结果",
      "An unmarked draft can request whole-article feedback without moving focus or changing text")
    let failure = try WorkspaceViewModel(source: source, reviewProvider: FailingReviewProvider())
    failure.beginReview()
    for _ in 0..<100 where failure.currentArticle?.phase == .running {
      try await Task.sleep(for: .milliseconds(2))
    }
    try expect(
      failure.notice?.contains("可重试的错误") == true && !failure.isEditorLocked,
      "Provider errors must be projected into visible retryable UI state")
    failure.dismissNotice()
    try expect(failure.notice == nil, "Dismissing a projected error is local UI state")
  }

  private struct InjectedReviewProvider: ReviewProviding {
    func changes(for request: ReviewRequest) async throws -> [ReviewChange] {
      let block = request.article.blocks[0]
      return [
        ReviewChange(
          blockID: block.id, before: block.plainText,
          after: "注入接口的结果", explanation: "测试接口")
      ]
    }
  }

  private struct FailingReviewProvider: ReviewProviding {
    struct Failure: LocalizedError {
      var errorDescription: String? { "可重试的错误" }
    }
    func changes(for request: ReviewRequest) async throws -> [ReviewChange] { throw Failure() }
  }

  private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw TestFailure(message: message) }
  }

  private struct TestFailure: Error {
    let message: String
  }
}
