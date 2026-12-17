import AppKit
import SwiftUI

struct ArticleSidebar: View {
  @ObservedObject var model: WorkspaceViewModel
  var body: some View {
    let articles = model.libraryArticles
    let counts = articles.reduce(into: [String: Int]()) { counts, article in
      if let name = model.folder(for: article.id) { counts[name, default: 0] += 1 }
    }
    List(selection: selection) {
      folderRow(nil, count: articles.count)
      ForEach(model.folders, id: \.self) { folder in
        folderRow(folder, count: counts[folder, default: 0])
      }
    }
    .environment(\.defaultMinListRowHeight, 32)
    .listStyle(.sidebar)
    .contentMargins(.top, 0, for: .scrollContent)
    .accessibilityLabel("文件夹")
    .navigationSplitViewColumnWidth(min: 200, ideal: WorkspaceLayout.sidebarWidth, max: 360)
    .toolbar {
      if model.state.presentation == .gallery && model.state.section == .articles {
        ToolbarItem {
          Button("新建文件夹", systemImage: "folder.badge.plus") { model.state.creatingFolder = true }
            .help("新建文件夹")
            .disabled(model.libraryLocation == nil)
        }
      }
    }
  }

  private var selection: Binding<String?> {
    Binding(
      get: { model.state.folder ?? "" },
      set: { value in
        if let value { model.browseFolder(value.isEmpty ? nil : value) }
      })
  }

  private func folderRow(_ name: String?, count: Int) -> some View {
    let selected = model.state.folder == name
    return HStack(spacing: 6) {
      Group {
        if name == WorkspaceStore.ideaFolderName {
          DraftAssistantMark()
        } else {
          Image(systemName: "folder")
            .font(.system(size: 15))
            .foregroundStyle(Color.accentColor)
        }
      }
      .frame(width: 17, height: 17)
      .accessibilityHidden(true)
      Text(name ?? "所有稿件")
        .font(.system(size: 13, weight: selected ? .semibold : .regular))
        .lineLimit(1)
      Spacer(minLength: 2)
      Text(count, format: .number)
        .font(.system(size: 13))
        .foregroundStyle(.secondary)
    }
    .frame(height: 32)
    .contentShape(Rectangle())
    .tag(name ?? "")
    .listRowInsets(EdgeInsets())
    .simultaneousGesture(
      TapGesture().onEnded {
        if selected { model.browseFolder(name) }
      })
  }
}

struct ArticleBrowser: View {
  @ObservedObject var model: WorkspaceViewModel
  let gallery: Bool

  var body: some View {
    let articles = model.filteredArticles.sorted { $0.updatedAt > $1.updatedAt }
    let sections = articleSections(articles)
    ScrollViewReader { reader in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: gallery ? 16 : 8) {
          ForEach(sections, id: \.title) { section in
            VStack(alignment: .leading, spacing: gallery ? 16 : 0) {
              Text(section.title)
                .font(.system(size: gallery ? 17 : 13, weight: .bold))
                .frame(height: gallery ? 32 : 28, alignment: .bottomLeading)
                .padding(.leading, gallery ? 0 : 17)
                .accessibilityAddTraits(.isHeader)
              if gallery {
                LazyVGrid(
                  columns: [GridItem(.adaptive(minimum: 182, maximum: 182), spacing: 16)],
                  alignment: .leading, spacing: 16
                ) {
                  ForEach(section.articles) { article in entry(article) }
                }
              } else {
                LazyVStack(spacing: 0) {
                  ForEach(section.articles) { article in entry(article) }
                }
              }
            }
          }
        }
        .padding(.horizontal, gallery ? 16 : 8)
        .padding(.bottom, 16)
      }
      .onChange(of: model.state.selectedArticleID, initial: true) { _, id in
        if !gallery, let id { reader.scrollTo(id) }
      }
    }
    .overlay {
      if articles.isEmpty {
        if model.state.articleQuery.isEmpty {
          ContentUnavailableView {
            Label("没有稿件", systemImage: "note.text")
          } actions: {
            Button("新建文章", action: model.createArticle)
          }
        } else {
          ContentUnavailableView.search(text: model.state.articleQuery)
        }
      }
    }
    .background(PaperTheme.paper)
    .accessibilityLabel(gallery ? "稿件画廊" : "文档列表")
  }

  private func articleSections(_ articles: [ArticleViewState]) -> [(
    title: String, articles: [ArticleViewState]
  )] {
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: .now)
    var sections: [(title: String, articles: [ArticleViewState])] = []
    for article in articles {
      let date = article.updatedAt
      let days =
        calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: today).day ?? 0
      let title: String
      switch days {
      case ...0: title = "今天"
      case 1: title = "昨天"
      case 2...7: title = "过去 7 天"
      case 8...30: title = "过去 30 天"
      default:
        let sameYear = calendar.isDate(date, equalTo: today, toGranularity: .year)
        title = date.formatted(
          (sameYear ? Date.FormatStyle().month(.wide) : .dateTime.year()).locale(
            Locale(identifier: "zh_CN")))
      }
      if sections.last?.title != title { sections.append((title, [])) }
      sections[sections.count - 1].articles.append(article)
    }
    return sections
  }

  private func entry(_ article: ArticleViewState) -> some View {
    let selected = model.state.selectedArticleID == article.id
    let file = model.articleLocation(for: article.id)
    return Button {
      model.openArticle(article.id)
    } label: {
      if gallery {
        thumbnail(article)
      } else {
        listRow(article, selected: selected)
      }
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

  private func thumbnail(_ article: ArticleViewState) -> some View {
    VStack(spacing: 4) {
      VStack(alignment: .leading, spacing: 3) {
        if !article.title.isEmpty {
          Text(article.title).font(.system(size: 12, weight: .bold)).lineLimit(2)
        }
        ForEach(article.blocks.prefix(7)) { block in
          if let image = block.image {
            DocumentImagePreview(content: image)
              .frame(maxWidth: .infinity, maxHeight: 85)
          } else {
            Text(String(block.plainText.prefix(240)))
              .font(.system(size: 10)).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      .multilineTextAlignment(.leading)
      .foregroundStyle(PaperTheme.ink)
      .frame(width: 156, height: 120, alignment: .topLeading)
      .clipped()
      .frame(width: 182, height: 146)
      .background(PaperTheme.paper, in: RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(PaperTheme.separator))
      .padding(.bottom, 4)
      Text(article.displayTitle).font(.system(size: 13, weight: .semibold)).lineLimit(1)
      dateLabel(article.updatedAt)
    }
    .frame(width: 182, height: 196)
    .contentShape(Rectangle())
  }

  private func listRow(_ article: ArticleViewState, selected: Bool) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      Text(article.displayTitle).font(.system(size: 13, weight: .bold))
      HStack(spacing: 6) {
        dateLabel(article.updatedAt)
        Text(article.summary).font(.system(size: 12)).foregroundStyle(.secondary)
      }
    }
    .lineLimit(1)
    .padding(.horizontal, 17)
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: 56)
    .background(selected ? PaperTheme.selection : .clear, in: RoundedRectangle(cornerRadius: 10))
    .overlay(alignment: .bottom) {
      if !selected { Divider().padding(.leading, 17) }
    }
    .contentShape(Rectangle())
  }

  private func dateLabel(_ date: Date) -> some View {
    Text(
      date,
      format: Calendar.current.isDateInToday(date)
        ? .dateTime.hour().minute() : .dateTime.month().day()
    )
    .font(.system(size: 12))
    .foregroundStyle(.secondary)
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

extension ArticleViewState {
  fileprivate var summary: String {
    let firstLine = title.isEmpty ? displayTitle : nil
    for block in blocks {
      for line in block.plainText.split(whereSeparator: \.isNewline) {
        let text = line.trimmingCharacters(in: .whitespaces)
        if !text.isEmpty, String(text.prefix(36)) != firstLine { return String(text.prefix(100)) }
      }
      if block.image != nil { return "图片" }
      if block.kind == .table { return "表格" }
    }
    return "无其他文本"
  }
}
