import SwiftUI

struct WorkspaceCommands: Commands {
  @ObservedObject var model: WorkspaceViewModel
  let chooseFolder: () -> Void

  private var busy: Bool {
    model.state.sheet != nil || model.state.revisionToRead != nil || model.state.creatingFolder
  }

  private var writing: Bool {
    !busy && model.state.section == .articles && model.state.presentation != .gallery
      && model.currentArticle != nil
  }

  private var notionAction: String {
    switch model.notionStatus {
    case .queued: "等待发送"
    case .sending: "正在发送"
    case .waiting: "等待重试"
    case .needsAttention: "查看发送状态"
    case .published: "在 Notion 打开"
    case nil: "写完并保存到 Notion"
    }
  }

  var body: some Commands {
    CommandGroup(replacing: .appSettings) {
      Button("助手设置…") { model.showSheet(.agentSettings) }
        .keyboardShortcut(",", modifiers: .command)
        .disabled(busy || model.agent.profile == nil)
    }
    CommandGroup(replacing: .newItem) {
      Button("新建文章", action: model.createArticle)
        .keyboardShortcut("n", modifiers: .command)
        .disabled(busy)
      if model.libraryLocation != nil {
        Button("新建文件夹…") { model.state.creatingFolder = true }
          .keyboardShortcut("n", modifiers: [.command, .shift])
          .disabled(busy)
      }
    }
    CommandGroup(after: .saveItem) {
      if model.libraryLocation != nil {
        Button("立即保存", action: model.saveWriting)
          .keyboardShortcut("s", modifiers: .command)
          .disabled(!writing)
        Button("在 Finder 中显示", action: model.revealArticle)
          .disabled(!writing || model.articleLocation == nil)
      }
      Button("导出 Markdown 和附件…") { model.exportMarkdown.send() }
        .disabled(!writing)
      if model.libraryLocation != nil {
        Divider()
        Button(notionAction, action: model.finishWriting)
          .disabled(!writing || !model.canFinishWriting || model.isPublishingToNotion)
        Button("Notion 设置…") { model.showSheet(.notionSettings) }.disabled(busy)
        Divider()
        Button("打开稿件文件夹…", action: chooseFolder).disabled(busy)
        Button("重新读取稿件文件夹") { model.reloadFolder() }.disabled(busy)
        Button("稿件文件夹…") { model.showSheet(.libraryStorage) }.disabled(busy)
      }
    }
    CommandGroup(replacing: .appInfo) {
      Button("关于 Redraft") { model.showSheet(.about) }
    }
    CommandMenu("工作区") {
      Toggle("显示边栏", isOn: $model.state.sidebarVisible)
        .keyboardShortcut("s", modifiers: [.command, .control])
        .disabled(busy || (model.state.inspectorVisible && model.state.section == .articles))
      Button("搜索稿件", action: model.searchArticles)
        .keyboardShortcut("f", modifiers: [.command, .shift])
        .disabled(busy || model.state.section != .articles)
      Button("列表视图", action: model.showList)
        .keyboardShortcut("1", modifiers: .command)
        .disabled(busy || model.state.section != .articles)
      Button("画廊视图", action: model.showGallery)
        .keyboardShortcut("2", modifiers: .command)
        .disabled(busy || model.state.section != .articles)
      Divider()
      Button("Draft 助手", action: model.toggleAssistant).disabled(!writing)
      Button("查看修订稿…") { model.state.revisionToRead = model.manuscriptRevision }
        .disabled(!writing || model.manuscriptRevision == nil)
      Button("复制段落摘录", action: model.copyExcerptForAgent)
        .disabled(!writing || model.agentExcerpt == nil)
      Button("字数统计") { model.showSheet(.statistics) }.disabled(!writing)
      Divider()
      Button("批注这段…") { model.showSheet(.customMark) }
        .disabled(!writing || model.selectedBlock == nil || model.isEditorLocked)
      Button("批注范围", action: model.showReviewScope).disabled(!writing)
      Button("阅读本轮批注", action: model.enterReview)
        .keyboardShortcut(.return, modifiers: .command)
        .disabled(!writing || model.currentArticle?.phase != .ready)
      Button("段落轨迹", action: model.showProvenance)
        .disabled(!writing || model.selectedBlock == nil)
      Button("改写范例", action: model.openExamples)
        .disabled(busy || model.state.section == .examples)
    }
    CommandGroup(replacing: .help) {
      Button("快捷键") { model.showSheet(.shortcuts) }.keyboardShortcut("/", modifiers: .command)
    }
  }
}
