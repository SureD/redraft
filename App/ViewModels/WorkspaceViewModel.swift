import AppKit
import Combine
import Foundation
import RedraftCore

@MainActor
final class WorkspaceViewModel: ObservableObject {
  struct IdeaDraftFocusRequest: Equatable {
    let articleID: UUID
    let id = UUID()
  }

  @Published var linkedIdeaDraftIDs: Set<UUID> = []
  @Published var state: WorkspaceState {
    didSet {
      if oldValue.selectedArticleID != state.selectedArticleID || oldValue.section != state.section
      {
        pendingProofreadingEdit = nil
        proofreadingApplyingID = nil
        ideaDraftFocusRequest = nil
        refreshWritingAssistants()
      }
    }
  }
  var composingInEditor = false {
    didSet {
      if oldValue != composingInEditor { refreshWritingAssistants() }
    }
  }
  var editorCheckpoint: (() async throws -> Void)?
  let exportMarkdown = PassthroughSubject<Void, Never>()
  let proofreadingEditRequested = PassthroughSubject<ProofreadingEdit, Never>()
  @Published private(set) var proofreadingApplyingID: UUID?
  @Published private(set) var isFinishingWriting = false
  @Published private(set) var ideaDraftFocusRequest: IdeaDraftFocusRequest?
  let publishingQueue: NotionPublishingQueue?
  let notionUnavailable: String?
  private let store: WorkspaceStore
  private let selectInFinder: (URL) -> Void
  private let reviewProvider: any ReviewProviding
  let agent: WritingAgentSession
  private let proofreading: ProofreadingSession
  private var pendingProofreadingEdit: ProofreadingEdit?
  private var subscriptions: Set<AnyCancellable> = []
  private var editorConfirmation: Task<Void, any Error>?
  private var writingSave: Task<Void, any Error>?
  private var ideaTitleTasks: [UUID: Task<Void, Never>] = [:]
  private var isNavigating = false
  // A BlockNote undo can bring a removed block ID and its annotation scope back.
  private var removedMarks: [UUID: String] = [:]

  init(
    store: WorkspaceStore, reviewProvider: any ReviewProviding,
    proofreadingProvider: (any ProofreadingProviding)? = nil,
    proofreadingDelay: Duration = .milliseconds(750),
    publishingQueue: NotionPublishingQueue? = nil,
    notionUnavailable: String? = nil,
    agentRuntime: (any AgentRuntime)? = nil,
    agentDelay: Duration = .seconds(8),
    agentPreferences: UserDefaults = .standard,
    agentProfileStore: PersonalAgentProfileStore? = nil,
    agentExtensions: WritingAgentExtensions = .init(),
    selectInFinder: @escaping (URL) -> Void = {
      NSWorkspace.shared.activateFileViewerSelecting([$0])
    }
  ) {
    self.store = store
    self.selectInFinder = selectInFinder
    self.reviewProvider = reviewProvider
    self.publishingQueue = publishingQueue
    self.notionUnavailable = notionUnavailable
    proofreading = ProofreadingSession(provider: proofreadingProvider, delay: proofreadingDelay)
    agent = WritingAgentSession(
      runtime: agentRuntime, delay: agentDelay, preferences: agentPreferences,
      library: store.libraryLocation, profileStore: agentProfileStore, extensions: agentExtensions)
    var state = WorkspaceState()
    state.selectedArticleID = store.sessions.first?.document.id
    self.state = state
    store.changes.sink { [weak self] _ in
      self?.reconcileState()
      self?.refreshWritingAssistants()
      self?.objectWillChange.send()
    }.store(in: &subscriptions)
    agent.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }.store(in: &subscriptions)
    proofreading.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }.store(in: &subscriptions)
    publishingQueue?.objectWillChange.sink { [weak self] _ in
      self?.objectWillChange.send()
    }.store(in: &subscriptions)
    refreshWritingAssistants()
  }

  deinit {
    for task in ideaTitleTasks.values { task.cancel() }
  }

  convenience init(
    source: any WorkspaceContentSource, reviewProvider: any ReviewProviding,
    proofreadingProvider: (any ProofreadingProviding)? = nil,
    proofreadingDelay: Duration = .milliseconds(750)
  ) throws {
    try self.init(
      store: WorkspaceStore(seed: source.load()), reviewProvider: reviewProvider,
      proofreadingProvider: proofreadingProvider, proofreadingDelay: proofreadingDelay)
  }

  var articles: [ArticleViewState] { store.sessions.map(ArticleViewState.init(session:)) }
  var examples: [RewriteExample] { store.examples }
  private var currentSession: ArticleSession? { store.session(for: state.selectedArticleID) }
  var currentArticle: ArticleViewState? { currentSession.map(ArticleViewState.init(session:)) }
  var libraryLocation: URL? { store.libraryLocation }
  func isInIdeaFolder(_ id: UUID) -> Bool { store.isInIdeaFolder(id) }
  func articleLocation(for id: UUID) -> URL? { store.articleLocation(for: id) }
  var articleLocation: URL? {
    guard state.section == .articles, let id = state.selectedArticleID else { return nil }
    return articleLocation(for: id)
  }
  var currentSaveStatus: LibrarySaveStatus? {
    guard let id = state.selectedArticleID, state.section == .articles else { return nil }
    return store.saveStatus(for: id)
  }
  var canFinishWriting: Bool {
    guard state.presentation != .gallery, let status = currentSaveStatus else { return false }
    return status != .empty && !isFinishingWriting
  }
  var notionStatus: NotionPublicationStatus? {
    guard state.section == .articles, let article = currentSession?.document else { return nil }
    return publishingQueue?.status(for: article)
  }
  var isPublishingToNotion: Bool {
    switch notionStatus {
    case .queued, .sending: true
    default: false
    }
  }
  var notionInspectionURL: URL? {
    guard let article = currentSession?.document else { return nil }
    return publishingQueue?.inspectionURL(for: article)
  }

  func checkpointAndSave() async throws {
    if let writingSave { return try await writingSave.value }
    let task = Task {
      try await confirmEditorChanges()
      try store.flush()
    }
    writingSave = task
    defer { writingSave = nil }
    try await task.value
  }

  private func confirmEditorChanges() async throws {
    if let editorConfirmation { return try await editorConfirmation.value }
    guard let editorCheckpoint else { return }
    let task = Task { try await editorCheckpoint() }
    editorConfirmation = task
    defer { editorConfirmation = nil }
    try await task.value
  }

  func saveWriting() {
    state.notice = nil
    Task {
      do { try await checkpointAndSave() } catch {
        if store.persistenceNotice == nil { showNotice("保存未完成：\(error.localizedDescription)") }
      }
    }
  }

  func revealLibrary() {
    if let libraryLocation { NSWorkspace.shared.open(libraryLocation) }
  }

  func revealArticle() {
    guard state.section == .articles, let id = state.selectedArticleID else { return }
    revealArticle(id)
  }

  func revealArticle(_ id: UUID) {
    guard let file = articleLocation(for: id) else { return }
    let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
    guard attributes?[.type] as? FileAttributeType == .typeRegular,
      file.resolvingSymlinksInPath().path == file.path
    else {
      if state.sheet == .libraryStorage { dismissSheet() }
      showNotice("找不到原文件「\(file.lastPathComponent)」。请在「文件」菜单中选择「重新读取稿件文件夹」。")
      return
    }
    selectInFinder(file)
  }

  func reloadFolder(manual: Bool = true) {
    guard libraryLocation != nil else { return }
    if manual { state.notice = nil }
    Task {
      do {
        try await checkpointAndSave()
        try store.reloadFolder()
        if currentSession == nil { newArticle() }
        if manual { showNotice("已重新读取稿件文件夹。") }
      } catch {
        if manual { showNotice("读取稿件文件夹未完成：\(error.localizedDescription)") }
      }
    }
  }

  func finishWriting() {
    guard canFinishWriting, let id = currentSession?.document.id else { return }
    if case .published(let url) = notionStatus {
      NSWorkspace.shared.open(url)
      return
    }
    guard let publishingQueue, publishingQueue.destination != nil else {
      showSheet(.notionSettings)
      return
    }
    switch notionStatus {
    case .queued, .sending: return
    case .waiting(let reason), .needsAttention(let reason):
      showNotice(reason)
      showSheet(.notionSettings)
      return
    default: break
    }
    isFinishingWriting = true
    state.notice = nil
    Task {
      defer { isFinishingWriting = false }
      do {
        try await checkpointAndSave()
        guard let article = currentArticle, article.id == id, state.section == .articles else {
          showNotice("当前稿件已切换，请打开要归档的稿件，重新选择「文件 → 写完并保存到 Notion」。")
          return
        }
        try publishingQueue.enqueue(article.document, title: article.displayTitle)
      } catch {
        showNotice("未能加入 Notion 发送队列：\(error.localizedDescription)")
      }
    }
  }

  var proofreadingStatus: ProofreadingStatus { proofreading.status }
  var proofreadingSuggestions: [ProofreadingSuggestion] { proofreading.suggestions }
  var proofreadingSource: ProofreadingSource? { proofreading.source }

  func retryProofreading() { proofreading.retry() }

  func dismissProofreadingSuggestion(_ suggestion: ProofreadingSuggestion) {
    proofreading.dismiss(suggestion)
  }

  func applyProofreadingSuggestion(_ suggestion: ProofreadingSuggestion) {
    guard pendingProofreadingEdit == nil, !isEditorLocked, let document = currentSession?.document
    else { return }
    guard !composingInEditor else {
      showNotice("请先确认正在输入的文字，再应用建议。")
      return
    }
    guard let edit = proofreading.edit(for: suggestion, in: document) else {
      showNotice("这段文字已有改动，正在检查最新正文。")
      return
    }
    pendingProofreadingEdit = edit
    proofreadingApplyingID = suggestion.id
    proofreadingEditRequested.send(edit)
  }

  func proofreadingEditFinished(_ edit: ProofreadingEdit, applied: Bool) {
    guard pendingProofreadingEdit == edit else { return }
    pendingProofreadingEdit = nil
    proofreadingApplyingID = nil
    if !applied { showNotice("未能应用这条建议，请查看当前正文后重试。") }
  }

  private func refreshWritingAssistants() {
    let article = state.section == .articles ? currentSession?.document : nil
    proofreading.update(isEditorLocked ? nil : article)
    // An untouched sheet has no durable article ID. Keep its conversation in the
    // manuscript folder's general thread so reopening a fresh sheet can resume it.
    agent.update(currentSaveStatus == .empty ? nil : article, isComposing: composingInEditor)
  }

  func stopAgentWork() {
    for task in ideaTitleTasks.values { task.cancel() }
    agent.stop()
  }
  func setAgentBackgroundEnabled(_ enabled: Bool) { agent.setBackgroundEnabled(enabled) }
  var agentLocatedBlockID: UUID? { agent.locatedBlockID }
  func selectAgentFinding(_ finding: AgentFinding) { agent.locate(finding) }

  var manuscriptRevision: ManuscriptRevisionPreview? { agent.manuscriptRevision }

  func isSavedManuscriptRevision(_ preview: ManuscriptRevisionPreview) -> Bool {
    guard store.session(for: preview.id) != nil else { return false }
    return store.libraryLocation == nil || store.saveStatus(for: preview.id) == .saved
  }

  func saveManuscriptRevision(_ preview: ManuscriptRevisionPreview) {
    navigateFromEditor {
      guard self.state.section == .articles, !self.composingInEditor,
        let active = self.manuscriptRevision, active.id == preview.id,
        self.currentArticle?.id == preview.sourceArticleID,
        self.currentSession?.document.revisionID == preview.sourceRevisionID
      else {
        self.showNotice("原稿已有更新，请从菜单打开这篇稿件的新修订。")
        return
      }
      guard !active.corrections.isEmpty else { return }
      do {
        if self.isSavedManuscriptRevision(active) {
          self.state.articleQuery = ""
          self.selectArticle(active.id)
        } else {
          if self.store.session(for: active.id) == nil {
            try self.store.insert(active.article)
          }
          try self.store.flush()
        }
      } catch { self.report(error) }
    }
  }

  var agentSelectedText: String? {
    guard !composingInEditor, let block = selectedBlock, block.kind == .text,
      state.selectedRange.length > 0,
      let range = try? block.text.range(forUTF16: state.selectedRange)
    else { return nil }
    return String(block.text.string[range])
  }

  @discardableResult
  func sendToAgent(_ prompt: String, selection: String? = nil) -> Bool {
    agent.send(prompt, selection: selection, checkpoint: checkpointForAgent)
  }

  private func checkpointForAgent() async throws {
    if !isEditorLocked { try await confirmEditorChanges() }
  }

  func retryAgentAction() { agent.retry(checkpoint: checkpointForAgent) }
  func cancelAgentAction() { agent.cancelCurrent() }
  func retryAgentHistory() { agent.retryHistory() }
  func rememberAgentNote(_ note: String) { agent.remember(note) }

  @discardableResult
  func saveAgentProfile(_ profile: PersonalAgentProfile) -> Bool { agent.saveProfile(profile) }

  func savedAgentDraftID(_ draft: AgentDraft) -> UUID? {
    guard let id = try? agent.draftID(draft, reserve: false), store.session(for: id) != nil else {
      return nil
    }
    return id
  }

  func createAgentDraft(_ draft: AgentDraft) {
    navigateFromEditor {
      do {
        guard let id = try self.agent.draftID(draft, reserve: true) else { return }
        if self.store.session(for: id) == nil {
          var document = try MarkdownDocumentCodec.decode(
            draft.markdown, fallbackTitle: draft.title
          ) { _ in nil }
          document.id = id
          document.source = .ai
          try self.store.insert(document)
        }
        self.state.articleQuery = ""
        self.selectArticle(id)
        try self.store.flush()
      } catch { self.report(error) }
    }
  }

  var notice: String? {
    store.persistenceNotice ?? state.notice
      ?? (state.dismissedAnnotationNotice == annotationNotice ? nil : annotationNotice)
  }

  private var annotationNotice: String? {
    switch currentSession?.review {
    case .noSuggestions: "本轮暂无批注"
    case .failed(let message): "批注失败：\(message)"
    default: nil
    }
  }

  var selectedBlock: DocumentBlock? {
    currentArticle?.blocks.first { $0.id == state.selectedBlockID }
  }

  var currentChange: ReviewChange? {
    currentArticle?.changes.first { $0.id == state.selectedChangeID }
  }

  var libraryArticles: [ArticleViewState] {
    store.librarySessions.map(ArticleViewState.init(session:))
  }
  var folders: [String] {
    var folders = Set(store.folders)
    if libraryLocation != nil || !linkedIdeaDraftIDs.isEmpty {
      folders.insert(WorkspaceStore.ideaFolderName)
    }
    return folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  func folder(for id: UUID) -> String? {
    linkedIdeaDraftIDs.contains(id) ? WorkspaceStore.ideaFolderName : store.folderName(for: id)
  }

  var filteredArticles: [ArticleViewState] {
    let query = state.articleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    return libraryArticles.filter { article in
      if query.isEmpty { return state.folder == nil || folder(for: article.id) == state.folder }
      return article.displayTitle.localizedCaseInsensitiveContains(query)
        || article.blocks.contains { $0.plainText.localizedCaseInsensitiveContains(query) }
    }
  }

  var filteredExamples: [RewriteExample] {
    let query = state.exampleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    return examples.filter { example in
      let matchesDecision =
        state.exampleFilter == .all
        || state.exampleFilter.rawValue == example.decision.rawValue
      let title = articles.first { $0.id == example.articleID }?.displayTitle ?? ""
      return matchesDecision
        && (query.isEmpty
          || [example.before, example.after, example.reason, example.displayTag, title].contains {
            $0.localizedCaseInsensitiveContains(query)
          })
    }
  }

  var isEditorLocked: Bool {
    state.section != .articles || currentArticle?.phase != .idle
  }
  var canRequestAnnotations: Bool {
    !isEditorLocked && state.sheet == nil && currentSession?.document.canRequestAnnotations == true
  }
  var markedCount: Int { currentArticle?.marks.count ?? 0 }
  var unresolvedCount: Int { currentArticle?.changes.filter { $0.decision == nil }.count ?? 0 }

  func toggleAssistant() {
    guard state.section == .articles, state.presentation != .gallery, currentArticle != nil else {
      return
    }
    let active = state.inspectorVisible && state.inspectorTab == .assistant
    state.inspectorTab = .assistant
    state.inspectorVisible = !active
  }

  func showGallery() { openGallery(searching: false) }
  func searchArticles() { openGallery(searching: true) }

  private func openGallery(searching: Bool) {
    navigateFromEditor {
      self.state.inspectorVisible = false
      self.state.section = .articles
      self.state.presentation = .gallery
      self.state.searchPresented = searching
    }
  }

  func showList() {
    navigateFromEditor {
      self.state.inspectorVisible = false
      self.state.articleQuery = ""
      self.state.presentation = .list
      let articles = self.filteredArticles
      if let first = articles.first {
        if !articles.contains(where: { $0.id == self.state.selectedArticleID }) {
          self.selectArticle(first.id)
        }
      } else if let folder = self.state.folder, self.state.articleQuery.isEmpty,
        self.state.selectedArticleID.flatMap(self.folder(for:)) != folder
      {
        self.newArticle()
      }
    }
  }

  func browseFolder(_ name: String?) {
    navigateFromEditor {
      self.state.articleQuery = ""
      self.state.folder = name
      self.state.section = .articles
      self.state.inspectorVisible = false
      if self.state.presentation == .list, let first = self.filteredArticles.first {
        if first.id != self.state.selectedArticleID { self.selectArticle(first.id) }
      } else {
        self.state.presentation = .gallery
      }
    }
  }

  func createFolder(named name: String) {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      try store.createFolder(named: name)
      browseFolder(name)
    } catch { report(error) }
  }

  func openArticle(_ id: UUID) {
    if state.section == .articles, state.selectedArticleID == id {
      if state.presentation == .gallery {
        state.articleQuery = ""
        if state.folder != nil, state.folder != folder(for: id) { state.folder = nil }
        state.presentation = .editor
      }
      return
    }
    navigateFromEditor { self.selectArticle(id) }
  }

  func syncIdeaDraft(id: UUID, text: String, suggestTitle: Bool) throws {
    try store.syncIdeaDraft(id: id, text: text)
    if suggestTitle { requestIdeaTitle(id: id, sourceText: text) }
  }

  func openIdeaDraft(id: UUID, text: String, allowCreation: Bool) async throws {
    guard !isNavigating, !isFinishingWriting, state.sheet == nil else {
      throw IdeaDraftError.editorBusy
    }
    let previousArticle = state.selectedArticleID
    let previousSection = state.section
    isNavigating = true
    defer { isNavigating = false }

    try await checkpointAndSave()
    try Task.checkCancellation()
    guard !isFinishingWriting, state.sheet == nil, state.selectedArticleID == previousArticle,
      state.section == previousSection
    else { throw IdeaDraftError.editorBusy }

    guard try store.prepareIdeaDraft(id: id, text: text, allowCreation: allowCreation) else {
      throw IdeaDraftError.missing
    }
    state.articleQuery = ""
    state.folder = WorkspaceStore.ideaFolderName
    selectArticle(id)
    ideaDraftFocusRequest = IdeaDraftFocusRequest(articleID: id)
    requestIdeaTitle(id: id, sourceText: text)
  }

  private func requestIdeaTitle(id: UUID, sourceText: String) {
    guard ideaTitleTasks[id] == nil, store.canSuggestIdeaTitle(id: id, sourceText: sourceText)
    else {
      return
    }
    ideaTitleTasks[id] = Task { [weak self, agent] in
      defer { self?.ideaTitleTasks[id] = nil }
      // The published draft already has its local title if this optional pass fails.
      guard let title = try? await agent.suggestIdeaTitle(from: sourceText),
        !Task.isCancelled, let self
      else { return }
      do {
        if state.selectedArticleID == id {
          try await confirmEditorChanges()
          guard !composingInEditor, !isFinishingWriting else { return }
        }
        try Task.checkCancellation()
        try store.applySuggestedIdeaTitle(title, id: id, sourceText: sourceText)
      } catch {
        // Keep the title already shown in the editor.
      }
    }
  }

  func createArticle() {
    navigateFromEditor(newArticle)
  }

  private enum IdeaDraftError: LocalizedError {
    case editorBusy, missing

    var errorDescription: String? {
      switch self {
      case .editorBusy: "请先完成主窗口中的操作，再打开灵感。"
      case .missing: "找不到这条灵感对应的稿件。可以检查原稿件文件夹后重试。"
      }
    }
  }

  func openExamples() {
    navigateFromEditor(showExamples)
  }

  private func navigateFromEditor(_ action: @escaping @MainActor () -> Void) {
    guard !isNavigating, state.sheet == nil else { return }
    guard state.presentation != .gallery, !isEditorLocked, editorCheckpoint != nil else {
      action()
      return
    }
    let articleID = state.selectedArticleID
    isNavigating = true
    Task {
      defer { isNavigating = false }
      do {
        try await confirmEditorChanges()
        guard state.sheet == nil, state.section == .articles, state.selectedArticleID == articleID
        else {
          return
        }
        action()
      } catch {
        showNotice(error.localizedDescription)
      }
    }
  }

  func selectArticle(_ id: UUID) {
    guard articles.contains(where: { $0.id == id }) else { return }
    if state.selectedArticleID != id { removedMarks.removeAll() }
    if state.presentation == .gallery {
      state.articleQuery = ""
      state.presentation = .editor
    }
    if state.folder != nil, state.folder != folder(for: id) { state.folder = nil }
    state.selectedArticleID = id
    state.section = .articles
    clearSelection()
  }

  func newArticle() {
    let article = Article(title: "", blocks: [DocumentBlock()])
    do {
      try store.insert(article, in: state.folder)
      state.articleQuery = ""
      selectArticle(article.id)
      selectBlock(article.blocks.first?.id)
    } catch { report(error) }
  }

  func deleteArticle(_ id: UUID) {
    do {
      try store.delete(id)
      ideaTitleTasks[id]?.cancel()
    } catch { report(error) }
  }

  func renameArticle(_ title: String) {
    guard !isEditorLocked, let session = currentSession, session.document.title != title else {
      return
    }
    let id = session.document.id
    ideaTitleTasks[id]?.cancel()
    store.keepManualIdeaTitle(for: id)
    do { try session.updateDocument { $0.title = title } } catch { report(error) }
  }

  func showExamples() {
    state.section = .examples
    state.sheet = nil
    state.notice = nil
  }

  func selectBlock(_ id: UUID?) {
    guard id == nil || currentArticle?.blocks.contains(where: { $0.id == id }) == true else {
      return
    }
    if state.selectedBlockID != id {
      state.selectedBlockID = id
      state.selectedRange = NSRange(location: 0, length: 0)
    }
  }

  func updateSelection(blockID: UUID, range: NSRange) {
    guard let block = currentArticle?.blocks.first(where: { $0.id == blockID }),
      block.kind == .text,
      isValid(range, in: block.text.string)
    else { return }
    if state.selectedBlockID != blockID { state.selectedBlockID = blockID }
    if state.selectedRange != range { state.selectedRange = range }
  }

  /// A delayed WebKit message must not overwrite a different draft, an external edit or a review.
  @discardableResult
  func commitEditorBlocks(_ blocks: [DocumentBlock], articleID: UUID, basedOn revision: UUID)
    -> Bool
  {
    guard !isEditorLocked, let session = currentSession, session.document.id == articleID,
      session.document.revisionID == revision
    else { return false }
    let ids = Set(blocks.map(\.id))
    let previousMarks = session.document.marks
    do {
      try session.updateDocument(basedOn: revision) { article in
        article.blocks = blocks
        article.marks = previousMarks.filter { ids.contains($0.key) }
        for (id, mark) in removedMarks where ids.contains(id) { article.marks[id] = mark }
      }
      removedMarks = removedMarks.filter { !ids.contains($0.key) }
      for (id, mark) in previousMarks where !ids.contains(id) { removedMarks[id] = mark }
      return true
    } catch {
      report(error)
      return false
    }
  }

  private func mutateSelectedArticle(_ mutate: (inout Article) -> Void) {
    guard !isEditorLocked, let session = currentSession else { return }
    do { try session.updateDocument(mutate) } catch { report(error) }
  }

  func markBlock(_ id: UUID, instruction: String) {
    let value = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty, currentArticle?.blocks.contains(where: { $0.id == id }) == true else {
      return
    }
    mutateSelectedArticle { $0.marks[id] = value }
  }

  func unmarkBlock(_ id: UUID) {
    mutateSelectedArticle { $0.marks.removeValue(forKey: id) }
  }

  func markSelection(instruction: String) {
    guard let id = state.selectedBlockID else {
      showNotice("先选择一个段落、图片或表格")
      return
    }
    markBlock(id, instruction: instruction)
  }

  func clearMarks() {
    mutateSelectedArticle { $0.marks.removeAll() }
  }

  /// An explicit, read-only handoff. Never includes other drafts, image bytes or past versions.
  var agentExcerpt: String? {
    guard !composingInEditor, let article = currentArticle, let block = selectedBlock else {
      return nil
    }
    let text: String
    if block.kind == .text, state.selectedRange.length > 0,
      let range = try? block.text.range(forUTF16: state.selectedRange)
    {
      text = String(block.text.string[range])
    } else if let image = block.image {
      text = [image.altText, image.caption].filter { !$0.isEmpty }.joined(separator: "\n")
    } else {
      text = block.plainText
    }
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return """
      Redraft · \(article.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "未命名文章" : article.title)
      文章：\(article.id)　基准版本：\(article.document.revisionID)　内容块：\(block.id)
      要求：\(article.marks[block.id] ?? "请阅读以下摘录，区分建议和需要查证的事实；查证时附上出处。")

      \(text)
      """
  }

  func copyExcerptForAgent() {
    guard let text = agentExcerpt else { return }
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    let copied = pasteboard.setString(text, forType: .string)
    showNotice(copied ? "摘录已复制。粘贴到你选用的 Agent 会话即可；Redraft 没有发送稿件。" : "未能写入剪贴板。")
  }

  func beginReview() {
    guard !composingInEditor else {
      showNotice("先确认正在输入的文字，再请求批注")
      return
    }
    guard canRequestAnnotations, let session = currentSession else { return }
    state.selectedChangeID = nil
    state.notice = nil
    state.dismissedAnnotationNotice = nil
    do { try session.beginReview(using: reviewProvider) } catch { report(error) }
  }

  func cancelReview() {
    guard state.section == .articles, state.sheet == nil, let session = currentSession,
      session.review.isRunning || session.review.isReady
    else { return }
    session.cancelReview()
    state.notice = "已取消本轮批注"
  }

  func enterReview() {
    guard let article = currentArticle,
      let change = currentChange ?? article.changes.first(where: {
        $0.blockID == state.selectedBlockID
      })
        ?? article.changes.first
    else { return }
    selectChange(change.id)
  }

  func showReviewScope() {
    guard state.section == .articles, state.sheet == nil, currentArticle != nil else { return }
    state.inspectorTab = .marks
    state.inspectorVisible = true
  }

  func showAnnotations(for blockID: UUID) {
    guard let change = currentArticle?.changes.first(where: { $0.blockID == blockID }) else {
      return
    }
    selectChange(change.id)
  }

  func selectChange(_ id: UUID) {
    guard state.section == .articles, state.sheet == nil,
      currentArticle?.phase == .ready
    else { return }
    guard let change = currentArticle?.changes.first(where: { $0.id == id }) else { return }
    state.selectedChangeID = id
    selectBlock(change.blockID)
    state.inspectorTab = .annotations
    state.inspectorVisible = true
  }

  func decide(_ decision: ReviewDecision) {
    guard let id = state.selectedChangeID else { return }
    decide(decision, changeID: id)
  }

  func decide(_ decision: ReviewDecision, changeID: UUID) {
    guard canEditReview, currentArticle?.changes.contains(where: { $0.id == changeID }) == true
    else { return }
    selectChange(changeID)
    if decision == .rewrite {
      startRewrite()
      return
    }
    do { try currentSession?.decide(decision, changeID: changeID) } catch { report(error) }
  }

  func startRewrite() {
    guard canEditReview, let change = currentChange, change.kind == .text
    else { return }
    state.rewriteText = change.rewrittenText.isEmpty ? change.after : change.rewrittenText
    state.rewriteReason = change.reason
    state.sheet = .rewrite
  }

  func updateChangeReason(_ text: String, changeID: UUID) {
    guard canEditReview else { return }
    do { try currentSession?.updateReason(text, changeID: changeID) } catch { report(error) }
  }

  func cancelRewrite() { dismissSheet() }

  func submitRewrite() {
    guard state.sheet == .rewrite, state.section == .articles,
      currentArticle?.phase == .ready, let change = currentChange, change.kind == .text,
      !state.rewriteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    do {
      try currentSession?.rewrite(
        changeID: change.id, text: state.rewriteText, reason: state.rewriteReason)
      dismissSheet()
    } catch { report(error) }
  }

  func completeReview(acceptRemaining: Bool = false) {
    guard canEditReview, let article = currentArticle, !article.changes.isEmpty else { return }
    do {
      try store.finishReview(articleID: article.id, acceptRemaining: acceptRemaining)
      showNotice("本轮改稿已完成")
    } catch { report(error) }
  }

  func selectExample(_ id: UUID) {
    guard let example = examples.first(where: { $0.id == id }),
      articles.contains(where: { $0.id == example.articleID })
    else { return }
    selectArticle(example.articleID)
    let identifiedSource = currentArticle?.blocks.first { $0.id == example.blockID }
    let source =
      identifiedSource
      ?? currentArticle?.blocks.first { block in
        (!example.before.isEmpty && block.plainText.contains(example.before))
          || (!example.after.isEmpty && block.plainText.contains(example.after))
      }
    selectBlock(source?.id)
    state.inspectorTab = .provenance
    state.inspectorVisible = true
  }

  func showProvenance() {
    guard state.section == .articles, state.sheet == nil, currentArticle != nil else { return }
    state.inspectorTab = .provenance
    state.inspectorVisible = true
  }

  func showSheet(_ sheet: WorkspaceSheet) {
    switch sheet {
    case .customMark:
      guard !isEditorLocked else { return }
      guard selectedBlock != nil else {
        showNotice("先选择一个段落、图片或表格")
        return
      }
      state.customInstruction = ""
    case .rewrite:
      startRewrite()
      return
    case .statistics:
      guard currentArticle != nil else { return }
    case .agentSettings:
      guard agent.profile != nil, state.sheet == nil else { return }
    case .libraryStorage, .notionSettings:
      guard libraryLocation != nil else { return }
    case .shortcuts, .about:
      break
    }
    state.sheet = sheet
  }

  func dismissSheet() { state.sheet = nil }

  func submitCustomMark() {
    guard state.sheet == .customMark, !isEditorLocked, selectedBlock != nil,
      !state.customInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else {
      return
    }
    markSelection(instruction: state.customInstruction)
    dismissSheet()
  }

  func showNotice(_ message: String) { state.notice = message }
  func dismissNotice() {
    state.notice = nil
    state.dismissedAnnotationNotice = annotationNotice
  }

  private func clearSelection() {
    composingInEditor = false
    if state.inspectorTab != .assistant {
      state.inspectorVisible = false
      state.inspectorTab = .marks
    }
    state.selectedBlockID = nil
    state.selectedRange = NSRange(location: 0, length: 0)
    state.selectedChangeID = nil
    state.sheet = nil
    state.notice = nil
    state.dismissedAnnotationNotice = nil
    state.customInstruction = ""
    state.rewriteText = ""
    state.rewriteReason = ""
  }

  /// Shared documents can change in another window while this window keeps its own selection.
  private func reconcileState() {
    if let folder = state.folder, !folders.contains(folder) { state.folder = nil }
    guard let article = currentArticle else {
      removedMarks.removeAll()
      let fallback = filteredArticles.first?.id
      state.selectedArticleID = fallback ?? articles.first?.id
      if fallback == nil, state.folder != nil { state.presentation = .gallery }
      clearSelection()
      return
    }
    if let id = state.selectedBlockID {
      if let block = article.blocks.first(where: { $0.id == id }) {
        if block.kind == .text, !isValid(state.selectedRange, in: block.text.string) {
          state.selectedRange = NSRange(location: block.text.string.utf16.count, length: 0)
        }
      } else {
        state.selectedBlockID = nil
        state.selectedRange = NSRange(location: 0, length: 0)
        if state.sheet == .customMark {
          dismissSheet()
          state.customInstruction = ""
        }
      }
    }
    if article.phase != .ready {
      if state.inspectorTab == .annotations {
        state.inspectorVisible = false
        state.inspectorTab = .marks
      }
      if state.selectedChangeID != nil { state.selectedChangeID = nil }
      if state.sheet == .rewrite {
        dismissSheet()
        state.rewriteText = ""
        state.rewriteReason = ""
      }
    } else if let id = state.selectedChangeID,
      !article.changes.contains(where: { $0.id == id })
    {
      state.selectedChangeID = nil
      if state.sheet == .rewrite { dismissSheet() }
    }
  }

  private var canEditReview: Bool {
    state.section == .articles && state.inspectorVisible && state.inspectorTab == .annotations
      && state.sheet == nil
      && currentArticle?.phase == .ready
  }

  private func report(_ error: Error) {
    showNotice("无法完成操作：\(error.localizedDescription)")
  }

  private func isValid(_ range: NSRange, in text: String) -> Bool {
    guard range.location >= 0, range.length >= 0, range.location <= text.utf16.count,
      range.length <= text.utf16.count - range.location, let indices = Range(range, in: text)
    else { return false }
    return indices.lowerBound.samePosition(in: text) != nil
      && indices.upperBound.samePosition(in: text) != nil
  }
}
