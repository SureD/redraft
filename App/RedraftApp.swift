import AppKit
import RedraftCore
import SwiftUI

@main
@MainActor
struct RedraftApp: App {
  @NSApplicationDelegateAdaptor(LibraryLifecycle.self) private var lifecycle

  var body: some Scene {
    Window("Redraft", id: "main") {
      switch lifecycle.launch {
      case .success(let workspace):
        WorkspaceView(model: workspace.model)
          .background(LibraryWindowCloseGuard(model: workspace.model))
          .onDisappear { lifecycle.flushCommittedChanges() }
      case .failure(let error):
        ContentUnavailableView {
          Label("无法打开本地文章库", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
          VStack(spacing: 8) {
            Text("\(error.localizedDescription)\n请检查磁盘或备份后重新打开 Redraft。")
            if let location = lifecycle.libraryLocation { Text(verbatim: location.path) }
          }.textSelection(.enabled)
        } actions: {
          if let location = lifecycle.libraryLocation {
            Button("在 Finder 中显示") {
              NSWorkspace.shared.activateFileViewerSelecting([location])
            }
          }
          Button("退出 Redraft") { NSApp.terminate(nil) }
        }
      }
    }
    .defaultSize(width: 1220, height: 820)
    .windowStyle(.hiddenTitleBar)
    .commands {
      if case .success(let workspace) = lifecycle.launch {
        WorkspaceCommands(model: workspace.model)
      }
    }
  }
}

@MainActor
private final class LibraryLifecycle: NSObject, NSApplicationDelegate {
  let launch: Result<(store: WorkspaceStore, model: WorkspaceViewModel), any Error>
  let libraryLocation: URL?
  private var terminationPending = false

  override init() {
    let location = Result { try SQLiteLibrary.location() }
    libraryLocation = try? location.get()
    launch = Result {
      let store = try WorkspaceStore(libraryAt: location.get())
      let model = WorkspaceViewModel(
        store: store, reviewProvider: DemoReviewProvider(),
        proofreadingProvider: LocalProofreadingProvider())
      model.newArticle()  // A new launch sheet is not a stored draft until the author changes it.
      return (store, model)
    }
    super.init()
  }

  func flushCommittedChanges() {
    if case .success(let workspace) = launch { try? workspace.store.flush() }
  }

  func applicationDidResignActive(_ notification: Notification) { flushCommittedChanges() }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard case .success(let workspace) = launch else { return .terminateNow }
    guard !terminationPending else { return .terminateLater }
    if workspace.model.isExportingLibrary {
      workspace.model.showNotice("请等 SQLite 导出结束后再退出。")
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
      sender.reply(toApplicationShouldTerminate: shouldQuit)
    }
    return .terminateLater
  }
}
