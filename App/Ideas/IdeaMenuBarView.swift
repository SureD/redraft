import SwiftUI

struct IdeaMenuBarView: View {
  @ObservedObject var store: IdeaStore
  let saveIdea: () -> Void
  let retrySync: () -> Void
  let openMainWindow: () -> Void
  let openDraft: (IdeaEntry.ID) -> Void
  @FocusState private var editorFocused: Bool
  @State private var showsAll = false

  private let recentCount = 2

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if store.issue != .load {
        composer
      } else {
        openButton.padding(.horizontal, 10)
      }
      if let issue = store.issue {
        issueRow(issue)
      } else if let issue = store.syncIssue {
        statusRow(
          issue == .chooseFolder ? "灵感已保存，选择稿件文件夹后同步" : "灵感已保存，同步尚未完成",
          button: issue == .chooseFolder ? "选择文件夹…" : "重试",
          action: retrySync)
      }
      if !store.entries.isEmpty {
        history
      }
    }
    .padding(12)
    .frame(width: 392)
    .defaultFocus($editorFocused, true)
  }

  private var openButton: some View {
    Button("打开 Redraft", systemImage: "macwindow", action: openMainWindow)
      .labelStyle(.titleAndIcon)
      .buttonStyle(.borderless)
      .controlSize(.small)
      .help("显示 Redraft 主窗口")
  }

  private var composer: some View {
    VStack(spacing: 0) {
      TextEditor(text: Binding(get: { store.draftText }, set: store.updateDraft))
        .font(.system(size: 15))
        .lineSpacing(4)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.never)
        .padding(.horizontal, 9)
        .padding(.top, 10)
        .frame(height: 168)
        .focused($editorFocused)
        .accessibilityLabel("灵感正文")
        .accessibilityIdentifier("idea-body")

      HStack(spacing: 12) {
        openButton
        Spacer()
        if store.entries.count > recentCount {
          Button(showsAll ? "收起历史" : "查看全部灵感", systemImage: showsAll ? "chevron.up" : "ellipsis") {
            showsAll.toggle()
          }
          .labelStyle(.iconOnly)
          .help(showsAll ? "收起历史" : "查看全部灵感")
        }
        Button("保存") {
          saveIdea()
          editorFocused = true
        }
        .accessibilityLabel("保存灵感")
        .disabled(!store.canSave)
      }
      .buttonStyle(.borderless)
      .controlSize(.small)
      .tint(.primary)
      .padding(.horizontal, 10)
      .frame(height: 28)
    }
    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    .overlay {
      RoundedRectangle(cornerRadius: 8)
        .strokeBorder(Color(nsColor: .separatorColor))
        .allowsHitTesting(false)
    }
  }

  @ViewBuilder
  private var history: some View {
    if showsAll {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(store.entries, content: historyRow)
        }
      }
      .scrollIndicators(.never)
      .frame(height: 132)
    } else {
      VStack(spacing: 0) {
        ForEach(store.entries.prefix(recentCount), content: historyRow)
      }
    }
  }

  private func historyRow(_ entry: IdeaEntry) -> some View {
    IdeaHistoryRow(entry: entry) {
      openDraft(entry.id)
    }
  }

  private func issueRow(_ issue: IdeaStore.Issue) -> some View {
    let message =
      switch issue {
      case .load: "无法打开灵感记录"
      case .draftWrite: "草稿保存失败"
      case .save: "灵感保存失败"
      }

    return statusRow(message, button: "重试") {
      retrySync()
      editorFocused = store.issue != .load
    }
  }

  private func statusRow(_ message: String, button: String, action: @escaping () -> Void)
    -> some View
  {
    HStack {
      Text(message)
        .foregroundStyle(.secondary)
      Spacer()
      Button(button, action: action).buttonStyle(.borderless)
    }
    .font(.system(size: 12))
    .padding(.horizontal, 10)
  }
}

private struct IdeaHistoryRow: View {
  let entry: IdeaEntry
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Text(preview)
        .font(.system(size: 13))
        .lineLimit(1)
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
        .padding(.horizontal, 10)
        .background(
          .primary.opacity(hovered ? 0.05 : 0),
          in: RoundedRectangle(cornerRadius: 5)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityHint("在 Redraft 编辑器中打开草稿")
    .onHover { hovered = $0 }
  }

  private var preview: String {
    let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
    return String(text.prefix(160)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
