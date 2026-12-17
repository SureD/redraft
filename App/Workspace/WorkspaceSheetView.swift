import AppKit
import RedraftCore
import SwiftUI

struct WorkspaceSheetView: View {
  @ObservedObject var model: WorkspaceViewModel
  let sheet: WorkspaceSheet

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack {
        Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
        Spacer()
        if sheet != .agentSettings {
          Button {
            model.dismissSheet()
          } label: {
            Image(systemName: "xmark.circle.fill").font(.title3)
          }
          .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("关闭")
          .keyboardShortcut(.cancelAction)
        }
      }
      sheetContent
    }
    .padding(28).frame(width: sheet == .shortcuts || sheet == .agentSettings ? 500 : 440)
    .foregroundStyle(PaperTheme.ink)
    .background(sheet == .agentSettings ? PaperTheme.paper : PaperTheme.reviewSurface)
  }

  private var title: String {
    switch sheet {
    case .customMark: "希望怎样改写？"
    case .rewrite: "写下自己的表达"
    case .shortcuts: "快捷键"
    case .statistics: "字数统计"
    case .about: "关于 Redraft"
    case .libraryStorage: "稿件文件夹"
    case .notionSettings: "保存到 Notion"
    case .agentSettings: "助手设置"
    }
  }

  @ViewBuilder private var sheetContent: some View {
    switch sheet {
    case .customMark:
      Text("要求会与选中的段落一起标记。").foregroundStyle(.secondary)
      TextField("例如：保留细节，语气再自然一些", text: $model.state.customInstruction, axis: .vertical)
        .lineLimit(3...5).textFieldStyle(.roundedBorder)
      actions(
        "添加标记",
        disabled: model.state.customInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
          .isEmpty
      ) {
        model.submitCustomMark()
      }
    case .rewrite:
      if let change = model.currentChange {
        VStack(alignment: .leading, spacing: 6) {
          Text("原文").font(.caption.weight(.medium)).foregroundStyle(PaperTheme.secondaryText)
          Text(change.before).font(.callout).lineLimit(5)
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("你的改写").font(.caption.weight(.medium)).foregroundStyle(PaperTheme.secondaryText)
        TextEditor(text: $model.state.rewriteText)
          .font(.body)
          .scrollContentBackground(.hidden)
          .frame(height: 130)
          .padding(8).background(PaperTheme.paper, in: RoundedRectangle(cornerRadius: 8))
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(PaperTheme.separator))
          .accessibilityLabel("重写内容")
      }
      TextField("取舍说明（可选）", text: $model.state.rewriteReason).textFieldStyle(.roundedBorder)
      actions(
        "选用这段改写",
        disabled: model.state.rewriteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ) {
        model.submitRewrite()
      }
    case .statistics:
      if let article = model.currentArticle {
        Text(article.displayTitle).foregroundStyle(.secondary)
        HStack(spacing: 40) {
          metric("字符", value: article.characterCount)
          metric("段落", value: article.blocks.filter { $0.kind == .text }.count)
          metric("图片", value: article.blocks.filter { $0.kind == .image }.count)
          metric("表格", value: article.blocks.filter { $0.kind == .table }.count)
        }.padding(.vertical, 12)
        Text("字符数包括标点、图注及单元格文字。").font(.caption).foregroundStyle(.secondary)
      }
      dismissButton
    case .about:
      HStack(alignment: .top, spacing: 18) {
        Image(nsImage: NSApp.applicationIconImage)
          .resizable().scaledToFit().frame(width: 70, height: 70).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 7) {
          Text("Redraft").font(.headline)
          Text("本地 Markdown 写作编辑器").foregroundStyle(.secondary)
          Text("macOS · BlockNote").font(.caption).foregroundStyle(.secondary)
        }
      }
      Divider()
      Text("稿件和附件保存在你选定的文件夹里。")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      dismissButton
    case .libraryStorage:
      libraryStorage
    case .notionSettings:
      NotionSettingsView(model: model)
    case .agentSettings:
      if let profile = model.agent.profile {
        AgentProfileEditor(
          model: model, profile: profile, automaticRevisionEnabled: model.agent.backgroundEnabled,
          selectedModel: (model.agent.runtime as? DSHAgentRuntime)?.route)
      }
    case .shortcuts:
      VStack(spacing: 12) {
        shortcut("新建文章", "⌘ N")
        shortcut("立即保存", "⌘ S")
        shortcut("搜索稿件", "⇧ ⌘ F")
        shortcut("切换边栏", "⌃ ⌘ S")
        shortcut("列表视图", "⌘ 1")
        shortcut("画廊视图", "⌘ 2")
        shortcut("阅读本轮批注", "⌘ ↩")
        Divider()
        shortcut("粗体 / 斜体 / 下划线", "⌘ B / I / U")
        shortcut("打开插入菜单", "/")
        shortcut("打开当前块的操作菜单", "⇧ F10")
        shortcut("从标题跳到正文开头", "↩")
        shortcut("从正文起点回到标题", "↑")
        shortcut("撤销 / 重做（正文）", "⌘ Z / ⌘ ⇧ Z")
        shortcut("显示快捷键", "⌘ /")
      }
      dismissButton
    }
  }

  @ViewBuilder private var libraryStorage: some View {
    if let location = model.libraryLocation {
      VStack(alignment: .leading, spacing: 10) {
        Text("本地文件夹").font(.headline)
        storagePath(location)
        HStack {
          Button("在 Finder 中显示", action: model.revealLibrary)
          Button("复制路径") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(location.path, forType: .string)
          }
        }
      }
      Text("每篇文章自动保存为 Markdown 文件。图片通过相对路径与稿件保存在同一文件夹内。")
        .font(.callout).foregroundStyle(PaperTheme.secondaryText).fixedSize(
          horizontal: false, vertical: true)
      if case .failed(let reason) = model.currentSaveStatus {
        VStack(alignment: .leading, spacing: 8) {
          Text(reason).font(.callout).foregroundStyle(PaperTheme.deletion).textSelection(.enabled)
          Button("重试保存", action: model.saveWriting)
        }
      }
      if let article = model.articleLocation {
        Divider()
        VStack(alignment: .leading, spacing: 10) {
          Text("当前稿件").font(.headline)
          storagePath(article)
          Button("在 Finder 中显示当前稿", action: model.revealArticle)
        }
      }
      dismissButton
    }
  }

  private func storagePath(_ url: URL) -> some View {
    Text(verbatim: url.path)
      .font(.system(.callout, design: .monospaced))
      .textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(10)
      .background(PaperTheme.paper, in: RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(PaperTheme.separator))
  }

  private var dismissButton: some View {
    HStack {
      Spacer()
      Button("完成", action: model.dismissSheet).keyboardShortcut(.defaultAction)
    }
  }

  private func actions(_ title: String, disabled: Bool = false, action: @escaping () -> Void)
    -> some View
  {
    HStack {
      Spacer()
      Button("取消", action: model.dismissSheet).keyboardShortcut(.cancelAction)
      Button(title, action: action).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        .disabled(disabled)
    }
  }

  private func metric(_ title: String, value: Int) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Text(value.formatted()).font(.system(size: 26, weight: .medium, design: .rounded))
      Text(title).font(.caption).foregroundStyle(.secondary)
    }
  }

  private func shortcut(_ title: String, _ keys: String) -> some View {
    HStack {
      Text(title)
      Spacer()
      Text(keys).foregroundStyle(.secondary).font(.system(.body, design: .monospaced))
    }
  }
}
