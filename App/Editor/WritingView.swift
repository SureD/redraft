import RedraftCore
import SwiftUI

struct WritingView: View {
  @ObservedObject var model: WorkspaceViewModel
  @State private var headerOffset: CGFloat = 0
  @State private var focusRequest = 0
  @FocusState private var titleFocused: Bool

  var body: some View {
    if let article = model.currentArticle {
      BlockNoteEditor(
        model: model, focusRequest: focusRequest, onFocusTitle: { titleFocused = true },
        onHeaderScroll: { headerOffset = $0 }
      )
      .overlay(alignment: .top) {
        GeometryReader { page in
          title(for: article)
            .font(.system(size: 24, weight: .bold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: WorkspaceLayout.titleHeight)
            .padding(.horizontal, WorkspaceLayout.textInset(for: page.size.width))
            .padding(.top, WorkspaceLayout.titleTop)
        }
        .frame(height: WorkspaceLayout.headerHeight)
        .offset(y: -headerOffset)
      }
      .clipped()
      .background(PaperTheme.paper)
    }
  }

  @ViewBuilder private func title(for article: ArticleViewState) -> some View {
    Group {
      if model.isEditorLocked {
        Text(article.title.isEmpty ? "未命名文章" : article.title)
          .lineLimit(1)
          .textSelection(.enabled)
          .accessibilityAddTraits(.isHeader)
      } else {
        TextField(
          "标题",
          text: Binding(
            get: { model.currentArticle?.title ?? "" },
            set: { if model.currentArticle?.id == article.id { model.renameArticle($0) } }),
          prompt: Text("标题").foregroundStyle(.tertiary)
        )
        .textFieldStyle(.plain)
        .disabled(model.state.presentation == .gallery)
        .focused($titleFocused)
        .accessibilityLabel("文章标题")
        .onSubmit { focusRequest += 1 }
      }
    }
    .foregroundStyle(PaperTheme.ink)
  }
}
