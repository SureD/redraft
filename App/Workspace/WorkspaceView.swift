import AppKit
import RedraftCore
import SwiftUI

struct WorkspaceView: View {
  @ObservedObject var model: WorkspaceViewModel
  var linkedIdeaDraftIDs: Set<UUID> = []
  @State private var detailWidth: CGFloat = 772
  @State private var folderName = ""

  var body: some View {
    NavigationSplitView(columnVisibility: columns) {
      ArticleSidebar(model: model)
    } detail: {
      HStack(spacing: 0) {
        if showsList {
          ArticleBrowser(model: model, gallery: false)
            .frame(width: listWidth)
          Divider()
        }
        ZStack {
          manuscript
            .opacity(browsing ? 0 : 1)
            .allowsHitTesting(!browsing)
            .accessibilityHidden(browsing)
          if browsing {
            ArticleBrowser(model: model, gallery: true)
              .searchable(
                text: $model.state.articleQuery, isPresented: $model.state.searchPresented,
                placement: .toolbar, prompt: "搜索稿件")
          }
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(PaperTheme.paper)
      .overlay(alignment: .bottom) {
        if let notice = model.notice { noticeBanner(notice) }
      }
      .onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: { width in
        var resize = Transaction(animation: nil)
        resize.disablesAnimations = true
        withTransaction(resize) { detailWidth = width }
      }
      .navigationTitle(model.state.folder ?? "所有稿件")
      .toolbar(removing: .title)
      .toolbar { windowToolbar }
    }
    .navigationSplitViewStyle(.balanced)
    .inspector(isPresented: inspector) {
      InspectorView(model: model)
        .inspectorColumnWidth(min: 300, ideal: 320, max: 450)
    }
    .frame(minWidth: 780, minHeight: 560)
    .environment(\.locale, Locale(identifier: "zh_CN"))
    .onChange(of: linkedIdeaDraftIDs, initial: true) { _, current in
      if model.linkedIdeaDraftIDs != current { model.linkedIdeaDraftIDs = current }
    }
    .sheet(item: $model.state.sheet) { sheet in WorkspaceSheetView(model: model, sheet: sheet) }
    .alert("新建文件夹", isPresented: $model.state.creatingFolder) {
      TextField("名称", text: $folderName)
      Button("取消", role: .cancel) {}
      Button("创建") { model.createFolder(named: folderName) }
        .disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .onChange(of: model.state.creatingFolder) { _, presented in
      if !presented { folderName = "" }
    }
    .sheet(item: $model.state.revisionToRead) { preview in
      ManuscriptRevisionSheet(model: model, preview: preview)
    }
  }

  private var browsing: Bool {
    model.state.section == .articles && model.state.presentation == .gallery
  }

  private var showsList: Bool {
    model.state.section == .articles && model.state.presentation == .list && !inspectorVisible
  }

  private var inspectorVisible: Bool {
    !browsing && model.state.inspectorVisible && model.state.section == .articles
      && model.currentArticle != nil
  }

  private var inspector: Binding<Bool> {
    Binding(get: { inspectorVisible }, set: { model.state.inspectorVisible = $0 })
  }

  private var columns: Binding<NavigationSplitViewVisibility> {
    Binding(
      get: { model.state.sidebarVisible && !inspectorVisible ? .all : .detailOnly },
      set: { visibility in
        if !inspectorVisible {
          model.state.sidebarVisible = visibility != .detailOnly
        } else if visibility == .all {
          model.state.inspectorVisible = false
          model.state.sidebarVisible = true
        }
      })
  }

  private var listWidth: CGFloat { min(250, max(176, detailWidth - 300)) }

  private var manuscript: some View {
    Group {
      if model.state.section == .examples {
        ExamplesView(model: model)
      } else if model.currentArticle != nil {
        WritingView(model: model)
      } else {
        ContentUnavailableView {
          Label("选择一篇文章或开始写作", systemImage: "note.text")
        } actions: {
          Button("新建文章", action: model.createArticle)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func noticeBanner(_ message: String) -> some View {
    HStack(spacing: 12) {
      Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
      Button("关闭提示", systemImage: "xmark", action: model.dismissNotice)
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 10)
    .glassEffect(.regular, in: .rect(cornerRadius: 18))
    .frame(maxWidth: 540)
    .padding(16)
  }

  @ToolbarContentBuilder private var windowToolbar: some ToolbarContent {
    if model.state.section == .examples {
      ToolbarItem(placement: .navigation) {
        Button("返回写作", systemImage: "chevron.left") { model.state.section = .articles }
          .help("返回写作")
      }
    } else if browsing {
      ToolbarItem(placement: .navigation) {
        let folder = model.state.folder ?? "所有稿件"
        Text(folder)
          .font(.headline)
          .lineLimit(1)
          .frame(maxWidth: detailWidth / 3, alignment: .leading)
          .padding(.leading, 12)
          .help(folder)
          .id(detailWidth)
      }
      .sharedBackgroundVisibility(.hidden)
      ToolbarItem {
        Button("列表视图", systemImage: "list.bullet", action: model.showList)
          .help("列表视图 · ⌘1")
      }
    } else if let article = model.currentArticle {
      // Remeasure only the filename so a long title cannot push actions into overflow.
      ToolbarItem(placement: .navigation) { documentTitle(article).id(detailWidth) }
        .sharedBackgroundVisibility(.hidden)
      ToolbarSpacer(.flexible)
    }
    if model.state.section == .articles {
      ToolbarItem(placement: .primaryAction) {
        Button("新建文章", systemImage: "plus", action: model.createArticle)
          .labelStyle(.titleAndIcon)
          .help("新建文章 · ⌘N")
      }
      if !browsing, model.currentArticle != nil {
        ToolbarItem(placement: .primaryAction) {
          AssistantButton(
            active: inspectorVisible && model.state.inspectorTab == .assistant,
            action: model.toggleAssistant)
        }
        .sharedBackgroundVisibility(.hidden)
      }
    }
  }

  private func documentTitle(_ article: ArticleViewState) -> some View {
    let list = showsList ? listWidth + 1 : 0
    let inset = WorkspaceLayout.textInset(for: detailWidth - list)
    // In unified windows the navigation area starts just after the sidebar or window controls.
    let origin: CGFloat = model.state.sidebarVisible && !inspectorVisible ? 4 : 136
    let leading = max(12, list + inset - origin)
    let newArticleWidth: CGFloat = 96
    let actions = newArticleWidth + AssistantButton.targetSize
    let available = max(72, detailWidth - origin - leading - actions - 48)
    return HStack(spacing: 8) {
      if let file = model.articleLocation {
        Button(action: model.revealArticle) {
          Text(verbatim: file.lastPathComponent)
            .truncationMode(.middle)
        }
        .buttonStyle(.plain)
        .help("在 Finder 中显示\n\(file.path)\n上次修改于\(article.updatedAt.formatted())")
        .accessibilityLabel("在 Finder 中显示「\(file.lastPathComponent)」")
        .contextMenu {
          Button("在 Finder 中显示", action: model.revealArticle)
          if model.libraryLocation != nil {
            Button("稿件文件夹…") { model.showSheet(.libraryStorage) }
          }
          Divider()
          ShareLink(item: file)
        }
      } else {
        Text(article.displayTitle).foregroundStyle(.secondary)
      }
      if case .failed(let message) = model.currentSaveStatus {
        Button("保存失败", systemImage: "exclamationmark.triangle") {
          model.showSheet(.libraryStorage)
        }
        .buttonStyle(.plain)
        .foregroundStyle(PaperTheme.deletion)
        .help(message)
        .fixedSize()
      }
    }
    .font(.system(size: 13, weight: .semibold))
    .lineLimit(1)
    .frame(maxWidth: min(420, available), alignment: .leading)
    .padding(.leading, leading)
  }
}

private struct AssistantButton: View {
  static let targetSize: CGFloat = 32
  let active: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      DraftAssistantMark.buttonIcon
        .frame(width: Self.targetSize, height: Self.targetSize)
        .background(
          active ? PaperTheme.inspiration.opacity(0.18) : hovering ? PaperTheme.fill : .clear,
          in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
    .help(active ? "收起 Draft 助手" : "打开 Draft 助手")
    .accessibilityLabel("Draft 助手")
    .accessibilityAddTraits(active ? .isSelected : [])
  }
}
