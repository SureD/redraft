import AppKit
import RedraftCore
import SwiftUI

@main
@MainActor
struct RedraftApp: App {
  @NSApplicationDelegateAdaptor(LibraryLifecycle.self) private var lifecycle

  var body: some Scene {
    Window("Redraft", id: "main") {
      WorkspaceScene(lifecycle: lifecycle, ideas: lifecycle.ideas)
    }
    .defaultSize(width: 1000, height: 660)
    .windowToolbarStyle(.unified)
    .commands { WorkspaceSceneCommands(lifecycle: lifecycle) }
  }
}

private struct WorkspaceScene: View {
  @ObservedObject var lifecycle: LibraryLifecycle
  @ObservedObject var ideas: IdeaStore

  var body: some View {
    content.background(
      LibraryWindowCloseGuard(
        register: lifecycle.registerMainWindow, checkpoint: lifecycle.checkpointMainWindow))
  }

  @ViewBuilder private var content: some View {
    if let workspace = lifecycle.workspace {
      WorkspaceView(
        model: workspace.model,
        linkedIdeaDraftIDs: Set(
          ideas.entries.compactMap {
            guard let link = $0.draftLink, link.hasCreatedDraft,
              link.folder.path == workspace.folder.path
            else { return nil }
            return $0.id
          })
      )
      .id(workspace.folder)
      .onDisappear { try? workspace.store.flush() }
    } else {
      ContentUnavailableView {
        if lifecycle.launchError == nil {
          Label("打开稿件文件夹", systemImage: "folder")
        } else {
          Label("无法打开稿件文件夹", systemImage: "folder.badge.questionmark")
        }
      } description: {
        VStack(spacing: 8) {
          if let error = lifecycle.launchError {
            Text(error)
            if let folder = lifecycle.attemptedFolder { Text(verbatim: folder.path) }
          } else if lifecycle.pendingIdeaID != nil {
            Text("选择稿件文件夹后，就可以在这里继续写这条灵感。")
          } else {
            Text("从 Documents 或其他位置选择你的稿件文件夹。Redraft 会读取里面的 Markdown，并把新稿自动保存到这里。")
          }
        }.textSelection(.enabled)
      } actions: {
        Button("选择文件夹…", action: lifecycle.chooseFolder)
          .buttonStyle(.borderedProminent)
        if lifecycle.launchError != nil, lifecycle.attemptedFolder != nil {
          Button("重试", action: lifecycle.retryFolder)
        }
      }
      .frame(minWidth: 780, minHeight: 532)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .foregroundStyle(PaperTheme.ink)
      .tint(PaperTheme.accent)
      .background(PaperTheme.paper.ignoresSafeArea())
    }
  }
}

private struct WorkspaceSceneCommands: Commands {
  @ObservedObject var lifecycle: LibraryLifecycle

  var body: some Commands {
    if let workspace = lifecycle.workspace {
      WorkspaceCommands(model: workspace.model, chooseFolder: lifecycle.chooseFolder)
    } else {
      CommandGroup(after: .newItem) {
        Button("打开稿件文件夹…", action: lifecycle.chooseFolder)
      }
    }
  }
}

@MainActor
private final class LibraryLifecycle: NSObject, NSApplicationDelegate, ObservableObject {
  struct Workspace {
    let folder: URL
    let store: WorkspaceStore
    let model: WorkspaceViewModel
  }

  @Published private(set) var workspace: Workspace?
  @Published private(set) var launchError: String?
  @Published private(set) var pendingIdeaID: IdeaEntry.ID?
  private(set) var attemptedFolder: URL?
  let ideas = IdeaStore()
  private static let folderPreference = "writingFolderPath"
  private static let migrationPreference = "legacyDraftsMigrated"
  private let directoryOverride = ProcessInfo.processInfo.environment["REDRAFT_DOCUMENTS_PATH"]
  private var choosingFolder = false
  private var openingIdea = false
  private var terminationPending = false
  private weak var mainWindow: NSWindow?
  private var ideaStatusItem: IdeaStatusItem?

  override init() {
    super.init()
    if let path = directoryOverride ?? UserDefaults.standard.string(forKey: Self.folderPreference) {
      guard path.hasPrefix("/") else {
        launchError = "稿件文件夹必须使用绝对路径。"
        return
      }
      openFolder(URL(fileURLWithPath: path, isDirectory: true), remember: false)
    }
  }

  func chooseFolder() {
    guard !choosingFolder, !openingIdea, let window = mainWindow,
      window.attachedSheet == nil
    else { return }
    choosingFolder = true
    Task {
      defer {
        choosingFolder = false
        openPendingIdea()
      }
      do {
        try await workspace?.model.checkpointAndSave()
        let panel = NSOpenPanel()
        panel.title = "打开稿件文件夹"
        panel.prompt = "打开"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL =
          workspace?.folder ?? attemptedFolder
          ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard await panel.beginSheetModal(for: window) == .OK, let folder = panel.url else {
          return
        }
        openFolder(folder, remember: true)
      } catch {
        workspace?.model.showNotice("当前稿件保存未完成：\(error.localizedDescription)")
      }
    }
  }

  func retryFolder() {
    if let attemptedFolder { openFolder(attemptedFolder, remember: directoryOverride == nil) }
    openPendingIdea()
  }

  func saveIdea() {
    guard !terminationPending, let idea = ideas.save(to: workspace?.folder) else { return }
    guard let workspace else {
      ideas.syncIssue = .chooseFolder
      return
    }
    syncPendingIdeas(in: workspace, suggestingTitleFor: idea.id)
  }

  private func retryIdeaSync() {
    if ideas.issue == .save {
      saveIdea()
      return
    }
    let wasRecoveringCapture = ideas.issue != nil
    if wasRecoveringCapture { ideas.retry() }
    guard ideas.issue == nil else { return }
    if let workspace {
      syncPendingIdeas(in: workspace)
    } else if wasRecoveringCapture {
      showIdeaFolderSetupIfNeeded()
    } else {
      showMainWindow()
      chooseFolder()
    }
  }

  private func syncPendingIdeas(in workspace: Workspace, suggestingTitleFor id: IdeaEntry.ID? = nil)
  {
    var failed = false
    for idea in ideas.pendingDrafts(in: workspace.folder) {
      do {
        _ = try ideas.reserveDraft(for: idea.id, in: workspace.folder)
        try workspace.model.syncIdeaDraft(id: idea.id, text: idea.text, suggestTitle: idea.id == id)
        try ideas.markDraftCreated(for: idea.id)
      } catch {
        failed = true
      }
    }
    ideas.syncIssue = failed ? .write : nil
  }

  func requestIdeaDraft(_ id: IdeaEntry.ID) {
    guard !terminationPending else { return }
    pendingIdeaID = id
    showMainWindow()
    openPendingIdea()
  }

  private func openPendingIdea() {
    guard !openingIdea, !choosingFolder, let id = pendingIdeaID,
      let entry = ideas.entries.first(where: { $0.id == id }),
      let folder = entry.draftLink?.folder ?? workspace?.folder
    else { return }

    openingIdea = true
    Task {
      defer {
        openingIdea = false
        if pendingIdeaID == id {
          pendingIdeaID = nil
        } else {
          openPendingIdea()
        }
      }
      do {
        guard mainWindow?.attachedSheet == nil, workspace?.model.state.sheet == nil,
          workspace?.model.isFinishingWriting != true
        else {
          workspace?.model.showNotice("请先完成主窗口中的操作，再从菜单栏打开灵感。")
          return
        }
        if workspace?.folder != folder {
          try await workspace?.model.checkpointAndSave()
          guard pendingIdeaID == id else { return }
          openFolder(folder, remember: directoryOverride == nil)
        }
        guard let workspace, workspace.folder == folder else { return }
        let link = try ideas.reserveDraft(for: id, in: folder)
        try await workspace.model.openIdeaDraft(
          id: id, text: entry.text, allowCreation: !link.hasCreatedDraft)
        if !link.hasCreatedDraft { try ideas.markDraftCreated(for: id) }
        if ideas.pendingDrafts(in: folder).isEmpty { ideas.syncIssue = nil }
      } catch {
        workspace?.model.showNotice("无法打开灵感草稿：\(error.localizedDescription) 可以从菜单栏重试。")
      }
    }
  }

  private func openFolder(_ url: URL, remember: Bool) {
    let folder = url.standardizedFileURL.resolvingSymlinksInPath()
    if workspace?.folder == folder { return }
    attemptedFolder = folder
    do {
      let store = try WorkspaceStore(libraryAt: folder)
      let queue = Result { try NotionPublishingQueue(folder: folder) }
      let model = WorkspaceViewModel(
        store: store, reviewProvider: DemoReviewProvider(),
        publishingQueue: try? queue.get(),
        notionUnavailable: queue.failure?.localizedDescription,
        agentRuntime: DSHAgentRuntime())
      migrateLegacyDrafts(into: store, model: model)
      if model.currentArticle == nil { model.newArticle() }
      workspace?.model.stopAgentWork()
      workspace?.model.publishingQueue?.stop()
      let opened = Workspace(folder: folder, store: store, model: model)
      workspace = opened
      model.publishingQueue?.start()
      launchError = nil
      if remember { UserDefaults.standard.set(folder.path, forKey: Self.folderPreference) }
      syncPendingIdeas(in: opened)
    } catch {
      if let workspace {
        workspace.model.showNotice(
          "无法打开「\(folder.lastPathComponent)」：\(error.localizedDescription)")
      } else {
        launchError = error.localizedDescription
      }
    }
  }

  private func migrateLegacyDrafts(into store: WorkspaceStore, model: WorkspaceViewModel) {
    let explicitLegacyPath = ProcessInfo.processInfo.environment["REDRAFT_LIBRARY_PATH"]
    guard directoryOverride == nil || explicitLegacyPath != nil else { return }
    let usesDefaultSource = explicitLegacyPath == nil
    if usesDefaultSource, UserDefaults.standard.bool(forKey: Self.migrationPreference) { return }
    do {
      let source = try WorkspaceStore.legacyLocation()
      if FileManager.default.fileExists(atPath: source.path) {
        let count = try store.importLegacyLibrary(at: source)
        if count > 0 { model.showNotice("已将 \(count) 篇旧稿迁入此文件夹。") }
      }
      if usesDefaultSource { UserDefaults.standard.set(true, forKey: Self.migrationPreference) }
    } catch {
      model.showNotice("旧版稿件迁入未完成。\(error.localizedDescription)")
    }
  }

  func registerMainWindow(_ window: NSWindow) { mainWindow = window }

  func checkpointMainWindow() async -> Bool {
    guard let model = workspace?.model else { return true }
    if model.isFinishingWriting {
      model.showNotice("稿件正在加入发送队列，请稍等片刻。")
      return false
    }
    do {
      try await model.checkpointAndSave()
      return true
    } catch {
      model.showNotice("窗口仍然打开。保存未完成：\(error.localizedDescription)")
      return false
    }
  }

  private func showMainWindow() {
    guard let mainWindow else { return }
    NSApp.activate()
    if mainWindow.isMiniaturized { mainWindow.deminiaturize(nil) }
    mainWindow.makeKeyAndOrderFront(nil)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    showIdeaFolderSetupIfNeeded()
    ideaStatusItem = IdeaStatusItem(
      store: ideas, saveIdea: { [weak self] in self?.saveIdea() },
      retrySync: { [weak self] in self?.retryIdeaSync() },
      openMainWindow: { [weak self] in self?.showMainWindow() },
      openDraft: { [weak self] in self?.requestIdeaDraft($0) })
  }

  private func showIdeaFolderSetupIfNeeded() {
    if workspace == nil, ideas.entries.contains(where: { $0.draftLink == nil }) {
      ideas.syncIssue = .chooseFolder
    }
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool
  {
    guard let mainWindow else { return true }
    if !mainWindow.isVisible || mainWindow.isMiniaturized { showMainWindow() }
    return false
  }

  func applicationDidResignActive(_ notification: Notification) {
    try? workspace?.store.flush()
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    guard !choosingFolder, pendingIdeaID == nil, workspace?.model.state.sheet == nil else { return }
    workspace?.model.reloadFolder(manual: false)
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard !terminationPending else { return .terminateLater }
    ideas.checkpointDraft()
    if ideas.hasUnpersistedChanges {
      let alert = NSAlert()
      alert.alertStyle = .warning
      alert.messageText = "灵感草稿未能保存"
      alert.informativeText = "可以从菜单栏打开灵感，复制草稿或重试。"
      alert.addButton(withTitle: "继续记录")
      alert.addButton(withTitle: "放弃未保存的修改并退出")
      guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
    }
    guard let workspace else { return .terminateNow }
    if workspace.model.isFinishingWriting {
      workspace.model.showNotice("稿件正在加入发送队列，请稍等片刻。")
      return .terminateCancel
    }
    terminationPending = true
    Task {
      let shouldQuit: Bool
      do {
        try await workspace.model.checkpointAndSave()
        shouldQuit = true
      } catch {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "稿件保存未完成"
        alert.informativeText = "\(error.localizedDescription)\n返回文章后可以确认输入、复制内容或重试保存。"
        alert.addButton(withTitle: "返回文章")
        alert.addButton(withTitle: "放弃未保存的更改并退出")
        shouldQuit = alert.runModal() == .alertSecondButtonReturn
      }
      terminationPending = false
      if shouldQuit {
        workspace.model.stopAgentWork()
        workspace.model.publishingQueue?.stop()
      }
      sender.reply(toApplicationShouldTerminate: shouldQuit)
    }
    return .terminateLater
  }
}

extension Result {
  fileprivate var failure: Failure? { if case .failure(let error) = self { error } else { nil } }
}
