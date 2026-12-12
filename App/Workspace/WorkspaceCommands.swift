import SwiftUI

struct WorkspaceCommands: Commands {
  @ObservedObject var model: WorkspaceViewModel
  let chooseFolder: () -> Void

  var body: some Commands {
    CommandGroup(replacing: .newItem) {
      Button("新建文章", action: model.createArticle).keyboardShortcut("n", modifiers: .command)
    }
    if model.libraryLocation != nil {
      CommandGroup(after: .saveItem) {
        Button("立即保存", action: model.saveWriting).keyboardShortcut("s", modifiers: .command)
        Button("在 Finder 中显示", action: model.revealArticle)
          .disabled(model.articleLocation == nil || model.state.sheet != nil)
        Divider()
        Button("写完并保存到 Notion", action: model.finishWriting)
          .disabled(
            !model.canFinishWriting || model.isPublishingToNotion || model.state.sheet != nil)
        Button("Notion 设置…") { model.showSheet(.notionSettings) }
        Divider()
        Button("打开稿件文件夹…", action: chooseFolder)
          .disabled(model.state.sheet != nil)
        Button("重新读取稿件文件夹") { model.reloadFolder() }
        Button("稿件文件夹…") { model.showSheet(.libraryStorage) }
      }
    }
    CommandGroup(replacing: .appInfo) {
      Button("关于 Redraft") { model.showSheet(.about) }
    }
    CommandMenu("工作区") {
      Toggle("显示文档列表", isOn: $model.state.sidebarVisible)
        .keyboardShortcut("s", modifiers: [.command, .control])
        .disabled(model.state.inspectorVisible && model.state.section == .articles)
      Divider()
      Button("阅读本轮批注", action: model.enterReview)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(
          model.state.section != .articles || model.state.sheet != nil
            || model.currentArticle?.phase != .ready)
      Button("段落轨迹", action: model.showProvenance)
        .disabled(model.state.section != .articles || model.selectedBlock == nil)
    }
    CommandGroup(replacing: .help) {
      Button("快捷键") { model.showSheet(.shortcuts) }.keyboardShortcut("/", modifiers: .command)
    }
  }
}
