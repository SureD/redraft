import AppKit
import RedraftCore
import SwiftUI

struct WorkspaceSheetView: View {
  @ObservedObject var model: WorkspaceViewModel
  let sheet: WorkspaceSheet

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      HStack {
        Text(title).font(.title2.weight(.semibold))
        Spacer()
        Button {
          model.dismissSheet()
        } label: {
          Image(systemName: "xmark.circle.fill").font(.title3)
        }
        .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("关闭")
        .keyboardShortcut(.cancelAction)
      }
      sheetContent
    }
    .padding(28).frame(width: sheet == .shortcuts ? 500 : 440)
    .foregroundStyle(PaperTheme.ink)
    .background(PaperTheme.reviewSurface)
  }

  private var title: String {
    switch sheet {
    case .customMark: "希望怎样改写？"
    case .rewrite: "写下自己的表达"
    case .shortcuts: "快捷键"
    case .statistics: "字数统计"
    case .about: "关于 Redraft"
    case .libraryStorage: "文章存储"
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
          Text("伴随式写作编辑器").foregroundStyle(.secondary)
          Text("macOS · BlockNote").font(.caption).foregroundStyle(.secondary)
        }
      }
      Divider()
      Text("文章保存在本机。Redraft 助手会随写作检查行文，你可以逐条把建议应用到正文。")
        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      dismissButton
    case .libraryStorage:
      libraryStorage
    case .shortcuts:
      VStack(spacing: 12) {
        shortcut("新建文章", "⌘ N")
        shortcut("立即保存", "⌘ S")
        shortcut("切换文章库", "⌃ ⌘ S")
        shortcut("显示 Redraft 助手或阅读待处理批注", "⌘ ↩")
        Divider()
        shortcut("粗体 / 斜体 / 下划线", "⌘ B / I / U")
        shortcut("插入图片、表格等内容", "/")
        shortcut("撤销 / 重做（正文）", "⌘ Z / ⌘ ⇧ Z")
        shortcut("显示快捷键", "⌘ /")
      }
      dismissButton
    }
  }

  @ViewBuilder private var libraryStorage: some View {
    if let location = model.libraryLocation {
      VStack(alignment: .leading, spacing: 10) {
        Text("本地 SQLite 文章库").font(.headline)
        storagePath(location)
        HStack {
          Button("在 Finder 中显示", action: model.revealLibrary)
          Button("复制路径") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(location.path, forType: .string)
          }
        }
      }
      Text("正文、图片、表格、批注及改稿历史自动保存到本机。可从「更多」导出 SQLite 并选择副本所在的文件夹。")
        .font(.callout).foregroundStyle(PaperTheme.secondaryText).fixedSize(
          horizontal: false, vertical: true)
      if case .failed(let reason) = model.currentSaveStatus {
        VStack(alignment: .leading, spacing: 8) {
          Text(reason).font(.callout).foregroundStyle(PaperTheme.deletion).textSelection(.enabled)
          Button("重试保存", action: model.saveWriting)
        }
      }
      if let export = model.lastSQLiteExport {
        Divider()
        VStack(alignment: .leading, spacing: 10) {
          Text("本次运行的最近导出").font(.headline)
          storagePath(export)
          Button("在 Finder 中显示导出的副本") {
            NSWorkspace.shared.activateFileViewerSelecting([export])
          }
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
