import AppKit
import SwiftUI

struct ArticleSidebar: View {
  @ObservedObject var model: WorkspaceViewModel
  let linkedIdeaDraftIDs: Set<UUID>
  @FocusState private var searchFocused: Bool
  @State private var ideasExpanded = true

  private let itemInset: CGFloat = 8
  private let itemSpacing: CGFloat = 8
  private let itemHeight: CGFloat = 36
  private let itemIconWidth: CGFloat = 20
  private let itemRadius: CGFloat = 8

  var body: some View {
    let results = model.filteredArticles
    let isSearching = !model.state.articleQuery.trimmingCharacters(in: .whitespacesAndNewlines)
      .isEmpty
    let showIdeaFolder =
      !isSearching && (model.libraryLocation != nil || !linkedIdeaDraftIDs.isEmpty)
    VStack(alignment: .leading, spacing: 0) {
      header
      WorkspaceLayout.toolbarDivider

      VStack(alignment: .leading, spacing: 8) {
        searchField
          .padding(.horizontal, WorkspaceLayout.toolbarInset)

        if results.isEmpty && !showIdeaFolder {
          emptyState(isSearching: isSearching)
        } else {
          articleList(results, showIdeaFolder: showIdeaFolder)
        }
      }
      .padding(.top, WorkspaceLayout.toolbarInset)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .foregroundStyle(PaperTheme.ink)
    .background(PaperTheme.librarySurface)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("文档列表")
    .onChange(of: model.ideaDraftFocusRequest) { _, request in
      if request != nil { ideasExpanded = true }
    }
    .onChange(of: linkedIdeaDraftIDs) { previous, current in
      if !current.isSubset(of: previous) { ideasExpanded = true }
    }
  }

  private func articleList(_ articles: [ArticleViewState], showIdeaFolder: Bool) -> some View {
    let ideaIDs =
      showIdeaFolder
      ? Set(
        articles.lazy.map(\.id).filter {
          linkedIdeaDraftIDs.contains($0) || model.isInIdeaFolder($0)
        })
      : []
    return ScrollView {
      LazyVStack(spacing: 4) {
        if showIdeaFolder {
          DisclosureGroup(isExpanded: $ideasExpanded) {
            ForEach(articles.filter { ideaIDs.contains($0.id) }) { article in
              articleRow(article)
                .padding(.leading, itemIconWidth)
            }
          } label: {
            HStack(spacing: itemSpacing) {
              itemIcon("folder", color: PaperTheme.secondaryText)
              Text(WorkspaceStore.ideaFolderName)
                .font(.system(size: 13, weight: .medium))
            }
            .frame(height: itemHeight)
          }
        }
        ForEach(articles.filter { !ideaIDs.contains($0.id) }) { article in articleRow(article) }
      }
      .padding(.horizontal, WorkspaceLayout.toolbarInset)
      .padding(.bottom, WorkspaceLayout.toolbarInset)
    }
  }

  private var header: some View {
    HStack(spacing: 0) {
      ToolbarIcon(title: "隐藏文档列表 · ⌃⌘S", symbol: "sidebar.left") {
        model.state.sidebarVisible = false
      }
      .frame(width: itemHeight)
      Text("文档")
        .font(.system(size: 13, weight: .semibold))
        .accessibilityAddTraits(.isHeader)
      Spacer(minLength: itemSpacing)
      ToolbarIcon(title: "新建文章 · ⌘N", symbol: "plus", action: model.createArticle)
    }
    .padding(.horizontal, WorkspaceLayout.toolbarInset)
    .frame(height: WorkspaceLayout.toolbarHeight)
  }

  private var searchField: some View {
    HStack(spacing: itemSpacing) {
      itemIcon("magnifyingglass", color: PaperTheme.secondaryText)
      TextField(
        "搜索文档", text: $model.state.articleQuery,
        prompt: Text("搜索文档").foregroundStyle(PaperTheme.secondaryText)
      )
      .textFieldStyle(.plain)
      .focused($searchFocused)
      .accessibilityLabel("搜索文档")
      .accessibilityHint("按标题或正文搜索")
      if !model.state.articleQuery.isEmpty {
        Button {
          model.state.articleQuery = ""
          searchFocused = true
        } label: {
          Image(systemName: "xmark.circle.fill")
            .frame(width: 24, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(PaperTheme.secondaryText)
        .help("清除搜索")
        .accessibilityLabel("清除搜索")
      }
    }
    .font(.system(size: 13))
    .padding(.horizontal, itemInset)
    .frame(height: itemHeight)
    .background(PaperTheme.fill, in: RoundedRectangle(cornerRadius: itemRadius))
    .overlay {
      if searchFocused {
        RoundedRectangle(cornerRadius: itemRadius).strokeBorder(PaperTheme.accent)
          .allowsHitTesting(false)
      }
    }
  }

  private func emptyState(isSearching: Bool) -> some View {
    Text(isSearching ? "没有匹配的文档" : "还没有文档")
      .font(.system(size: 13))
      .foregroundStyle(PaperTheme.secondaryText)
      .padding(.leading, WorkspaceLayout.toolbarInset + itemInset + itemIconWidth + itemSpacing)
      .padding(.trailing, WorkspaceLayout.toolbarInset + itemInset)
      .frame(height: itemHeight)
  }

  private func articleRow(_ article: ArticleViewState) -> some View {
    let selected = model.state.section == .articles && model.state.selectedArticleID == article.id
    let file = model.articleLocation(for: article.id)
    return Button {
      model.openArticle(article.id)
    } label: {
      HStack(spacing: itemSpacing) {
        itemIcon("doc.text", color: selected ? PaperTheme.accent : PaperTheme.secondaryText)
        Text(article.displayTitle)
          .font(.system(size: 13, weight: selected ? .semibold : .regular))
          .foregroundStyle(PaperTheme.ink)
          .lineLimit(1)
      }
      .padding(.horizontal, itemInset)
      .frame(maxWidth: .infinity, alignment: .leading)
      .frame(height: itemHeight)
      .background(
        selected ? PaperTheme.selection : .clear, in: RoundedRectangle(cornerRadius: itemRadius)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(file.map { "\(article.displayTitle)\n\($0.path)" } ?? article.displayTitle)
    .accessibilityAddTraits(selected ? .isSelected : [])
    .contextMenu {
      Button("打开文章") { model.openArticle(article.id) }
      if model.libraryLocation != nil {
        Button("在 Finder 中显示", systemImage: "folder") { model.revealArticle(article.id) }
          .disabled(file == nil)
      }
      Divider()
      Button("移到回收文件夹…", role: .destructive) { confirmDelete(article) }
    }
  }

  private func itemIcon(_ symbol: String, color: Color) -> some View {
    Image(systemName: symbol)
      .font(.system(size: 13))
      .foregroundStyle(color)
      .frame(width: itemIconWidth)
      .accessibilityHidden(true)
  }

  private func confirmDelete(_ article: ArticleViewState) {
    guard let window = NSApp.keyWindow else { return }
    let alert = NSAlert()
    alert.messageText = "移出“\(article.displayTitle)”？"
    alert.informativeText = "稿件将移到写作文件夹中的 .redraft/trash。"
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: "移出")
    alert.beginSheetModal(for: window) { response in
      if response == .alertSecondButtonReturn { model.deleteArticle(article.id) }
    }
  }
}
