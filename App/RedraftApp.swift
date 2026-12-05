import AppKit
import RedraftCore
import SwiftUI

@main
@MainActor
struct RedraftApp: App {
  @NSApplicationDelegateAdaptor(LibraryLifecycle.self) private var lifecycle

  var body: some Scene {
    Window("Redraft", id: "main") {
      WorkspaceScene(lifecycle: lifecycle)
    }
    .defaultSize(width: 1220, height: 820)
    .windowStyle(.hiddenTitleBar)
    .commands { WorkspaceSceneCommands(lifecycle: lifecycle) }
  }
}

private struct WorkspaceScene: View {
  @ObservedObject var lifecycle: LibraryLifecycle

  var body: some View {
    if let workspace = lifecycle.workspace {
      WorkspaceView(model: workspace.model)
        .id(workspace.folder)
        .background(LibraryWindowCloseGuard(model: workspace.model))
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
      .background(WindowAppearance())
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
  private(set) var attemptedFolder: URL?
  private static let folderPreference = "writingFolderPath"
  private static let migrationPreference = "legacyDraftsMigrated"
  private let directoryOverride = ProcessInfo.processInfo.environment["REDRAFT_DOCUMENTS_PATH"]
  private var choosingFolder = false
  private var terminationPending = false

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
    guard !choosingFolder, let window = NSApp.mainWindow ?? NSApp.keyWindow,
      window.attachedSheet == nil
    else { return }
    choosingFolder = true
    Task {
      defer { choosingFolder = false }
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
      workspace = Workspace(folder: folder, store: store, model: model)
      model.publishingQueue?.start()
      launchError = nil
      if remember { UserDefaults.standard.set(folder.path, forKey: Self.folderPreference) }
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

  func applicationDidResignActive(_ notification: Notification) {
    try? workspace?.store.flush()
  }

  func applicationDidBecomeActive(_ notification: Notification) {
    guard !choosingFolder, workspace?.model.state.sheet == nil else { return }
    workspace?.model.reloadFolder(manual: false)
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let workspace else { return .terminateNow }
    guard !terminationPending else { return .terminateLater }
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
