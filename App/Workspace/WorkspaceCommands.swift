import SwiftUI

struct WorkspaceCommands: Commands {
  @ObservedObject var model: WorkspaceViewModel

  var body: some Commands {
    CommandGroup(replacing: .newItem) {
      Button("新建文章", action: model.newArticle).keyboardShortcut("n", modifiers: .command)
    }
    if model.libraryLocation != nil {
      CommandGroup(after: .saveItem) {
        Button("立即保存", action: model.saveWriting).keyboardShortcut("s", modifiers: .command)
        Divider()
        Button("导出当前稿为 SQLite…") { model.exportSQLite(currentOnly: true) }
          .disabled(!model.canExportCurrentArticle || model.isExportingLibrary)
        Button("导出整库为 SQLite…") { model.exportSQLite(currentOnly: false) }
          .disabled(model.isExportingLibrary)
        Divider()
        Button("文章存储…") { model.showSheet(.libraryStorage) }
      }
    }
    CommandGroup(replacing: .appInfo) {
      Button("关于 Redraft") { model.showSheet(.about) }
    }
    CommandMenu("工作区") {
      Button("文章库") { model.state.sidebarVisible.toggle() }
        .keyboardShortcut("s", modifiers: [.command, .control])
      Divider()
      Button(model.currentArticle?.phase == .ready ? "阅读本轮批注" : "显示 Redraft 助手") {
        if model.currentArticle?.phase == .ready {
          model.enterReview()
        } else {
          model.state.inspectorVisible = false
          model.state.proofreadingVisible = true
        }
      }
      .keyboardShortcut(.return, modifiers: .command)
      .disabled(
        model.state.section != .articles || model.state.sheet != nil
          || model.currentArticle == nil)
      Button("段落轨迹", action: model.showProvenance)
        .disabled(model.state.section != .articles || model.selectedBlock == nil)
    }
    CommandGroup(replacing: .help) {
      Button("快捷键") { model.showSheet(.shortcuts) }.keyboardShortcut("/", modifiers: .command)
    }
  }
}
