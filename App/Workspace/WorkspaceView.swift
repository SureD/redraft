import AppKit
import RedraftCore
import SwiftUI

struct WorkspaceView: View {
  @ObservedObject var model: WorkspaceViewModel
  var linkedIdeaDraftIDs: Set<UUID> = []
  @State private var revisionToRead: ManuscriptRevisionPreview?

  var body: some View {
    HStack(spacing: 0) {
      if showsDocuments {
        ArticleSidebar(model: model, linkedIdeaDraftIDs: linkedIdeaDraftIDs)
          .frame(width: WorkspaceLayout.documentListWidth)
        columnDivider
      }
      VStack(spacing: 0) {
        windowToolbar
        WorkspaceLayout.toolbarDivider
        manuscript
      }
      if inspectorVisible {
        columnDivider
        InspectorView(model: model)
          .frame(width: 320)
      }
    }
    .frame(minWidth: 780, minHeight: 532)
    .foregroundStyle(PaperTheme.ink)
    .tint(PaperTheme.accent)
    .environment(\.locale, Locale(identifier: "zh_CN"))
    .background(PaperTheme.paper.ignoresSafeArea())
    .background(WindowAppearance())
    .sheet(item: $model.state.sheet) { sheet in WorkspaceSheetView(model: model, sheet: sheet) }
    .sheet(item: $revisionToRead) { preview in
      ManuscriptRevisionSheet(model: model, preview: preview)
    }
  }

  private var columnDivider: some View {
    Rectangle().fill(PaperTheme.separator).frame(width: 1)
  }

  private var manuscript: some View {
    Group {
      if model.state.section == .examples {
        ExamplesView(model: model)
      } else if model.currentArticle != nil {
        WritingView(model: model)
      } else {
        VStack(spacing: 16) {
          Text("选择一篇文章或开始写作").font(.title3.weight(.medium))
          Button("新建文章", action: model.createArticle).buttonStyle(.borderedProminent)
        }
        .padding(24)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(PaperTheme.paper)
    .overlay(alignment: .bottom) {
      if let notice = model.notice {
        noticeBanner(notice)
      }
    }
  }

  private func noticeBanner(_ message: String) -> some View {
    HStack(spacing: 12) {
      Text(message)
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
      Button(action: model.dismissNotice) {
        Image(systemName: "xmark").frame(width: 24, height: 24)
      }
      .buttonStyle(.plain)
      .foregroundStyle(PaperTheme.secondaryText)
      .accessibilityLabel("关闭提示")
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(PaperTheme.reviewSurface, in: RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(PaperTheme.separator))
    .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
    .frame(maxWidth: 540)
    .padding(16)
  }

  private var inspectorVisible: Bool {
    model.state.inspectorVisible && model.state.section == .articles && model.currentArticle != nil
  }

  private var showsDocuments: Bool {
    model.state.sidebarVisible && !inspectorVisible
  }

  private var assistantVisible: Bool {
    inspectorVisible && model.state.inspectorTab == .assistant
  }

  private var windowToolbar: some View {
    HStack(spacing: 8) {
      if assistantVisible {
        ToolbarIcon(title: "返回文档列表", symbol: "sidebar.left") {
          model.state.inspectorVisible = false
          model.state.sidebarVisible = true
        }
      } else if inspectorVisible {
        ToolbarIcon(title: "关闭审阅", symbol: "chevron.left", text: "关闭审阅") {
          model.state.inspectorVisible = false
        }
      } else {
        if !showsDocuments {
          ToolbarIcon(title: "显示文档列表 · ⌃⌘S", symbol: "sidebar.left") {
            model.state.sidebarVisible = true
          }
          ToolbarIcon(title: "新建文章 · ⌘N", symbol: "plus", action: model.createArticle)
        }
        if model.state.section == .examples {
          ToolbarIcon(title: "返回写作", symbol: "chevron.left", text: "返回写作") {
            model.state.section = .articles
          }
        }
      }
      if let file = model.articleLocation {
        articleFileButton(file)
      }
      Spacer(minLength: 8)
      if !inspectorVisible || assistantVisible, model.state.section == .articles {
        switch model.currentArticle?.phase {
        case .ready:
          ToolbarIcon(
            title: "阅读本轮批注", symbol: "text.bubble", text: "待审阅", action: model.enterReview)
        case .running:
          ToolbarIcon(
            title: "查看批注进度", symbol: "clock", text: "批注中", action: model.showReviewScope)
        default:
          EmptyView()
        }
      }
      if model.state.section == .articles, model.currentArticle != nil {
        assistantButton
      }
      if let status = model.currentSaveStatus, status != .empty {
        saveStatusButton(status)
      }
      if model.canFinishWriting || model.isFinishingWriting {
        notionButton
      }
      moreMenu
    }
    .padding(.horizontal, WorkspaceLayout.toolbarInset)
    .frame(height: WorkspaceLayout.toolbarHeight)
    .background(PaperTheme.paper)
  }

  private func articleFileButton(_ file: URL) -> some View {
    let name = file.lastPathComponent
    let help = "在 Finder 中显示\n\(file.path)"
    return ViewThatFits(in: .horizontal) {
      ToolbarIcon(title: help, symbol: "folder", text: name, action: model.revealArticle)
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(minWidth: 108, idealWidth: 108, maxWidth: 320, alignment: .leading)
      ToolbarIcon(title: help, symbol: "folder", action: model.revealArticle)
    }
    .accessibilityLabel("在 Finder 中显示「\(name)」")
    .layoutPriority(-1)
  }

  private var assistantButton: some View {
    ToolbarIcon(
      title: assistantVisible ? "收起 Draft 助手" : "打开 Draft 助手",
      symbol: "bubble.left", text: "Draft 助手", selected: assistantVisible
    ) {
      if assistantVisible {
        model.state.inspectorVisible = false
      } else {
        model.state.inspectorTab = .assistant
        model.state.inspectorVisible = true
      }
    }
  }

  private func saveStatusButton(_ status: LibrarySaveStatus) -> some View {
    let label: (text: String, symbol: String) =
      switch status {
      case .saving: ("正在保存", "arrow.trianglehead.clockwise")
      case .saved: ("已保存", "checkmark.circle")
      case .failed: ("保存失败", "exclamationmark.triangle")
      case .empty: ("空白新稿", "doc")
      }
    let failure: String? = if case .failed(let reason) = status { reason } else { nil }
    return Button {
      model.showSheet(.libraryStorage)
    } label: {
      Label(label.text, systemImage: label.symbol)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(failure == nil ? PaperTheme.secondaryText : PaperTheme.deletion)
        .accessibilityLabel(label.text)
        .padding(.horizontal, 8)
        .frame(minHeight: 32)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(failure ?? "查看 Markdown 文件在 Finder 中的位置")
    .accessibilityHint("打开文章存储信息")
  }

  private var notionButton: some View {
    let label: (text: String, symbol: String, help: String) =
      switch model.notionStatus {
      case .queued: ("等待发送", "clock", "已保存到本机，等待发送到 Notion")
      case .sending: ("正在发送", "arrow.up.circle", "正在保存到 Notion")
      case .waiting(let message): ("等待重试", "clock", message)
      case .needsAttention(let message): ("查看发送状态", "exclamationmark.circle", message)
      case .published: ("在 Notion 打开", "arrow.up.right.square", "打开已保存的 Notion 页面")
      case nil: ("写完", "paperplane", "将当前稿件保存到 Notion")
      }
    return ToolbarIcon(title: label.help, symbol: label.symbol, text: label.text) {
      model.finishWriting()
    }
    .disabled(model.isFinishingWriting || model.isPublishingToNotion)
  }

  private var moreMenu: some View {
    Menu {
      if let article = model.currentArticle, model.state.section == .articles {
        if let preview = model.manuscriptRevision {
          Button("查看修订稿…") { revisionToRead = preview }
          Divider()
        }
        if article.phase == .ready {
          Button("查看本轮批注", action: model.enterReview)
        }
        Button("批注这段…") { model.showSheet(.customMark) }
          .disabled(model.selectedBlock == nil || model.isEditorLocked)
        Button("批注范围", action: model.showReviewScope)
        Button("段落轨迹", action: model.showProvenance).disabled(model.selectedBlock == nil)
        Divider()
        Button("复制段落摘录", action: model.copyExcerptForAgent)
          .disabled(model.agentExcerpt == nil)
        Button("导出 Markdown 和附件…") { model.exportMarkdown.send() }
        Divider()
      }
      if model.libraryLocation != nil {
        Button("稿件文件夹…") { model.showSheet(.libraryStorage) }
        Button("在 Finder 中显示当前稿", action: model.revealArticle)
          .disabled(model.articleLocation == nil)
        Button("重新读取稿件文件夹") { model.reloadFolder() }
        Button("Notion 设置…") { model.showSheet(.notionSettings) }
        Divider()
      }
      Button("改写范例", action: model.openExamples)
      Button("字数统计") { model.showSheet(.statistics) }.disabled(model.currentArticle == nil)
      Button("快捷键") { model.showSheet(.shortcuts) }
      Button("关于 Redraft") { model.showSheet(.about) }
    } label: {
      Image(systemName: "ellipsis").font(.system(size: 16, weight: .medium))
        .foregroundStyle(PaperTheme.secondaryText)
        .frame(width: 36, height: 32)
        .contentShape(Rectangle())
    }
    .menuStyle(.borderlessButton)
    .menuIndicator(.hidden)
    .fixedSize()
    .help("更多")
    .accessibilityLabel("更多")
  }
}
