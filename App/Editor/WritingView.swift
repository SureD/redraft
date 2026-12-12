import RedraftCore
import SwiftUI

struct WritingView: View {
  @ObservedObject var model: WorkspaceViewModel
  @State private var focusRequest = 0
  @FocusState private var titleFocused: Bool

  var body: some View {
    if let article = model.currentArticle {
      GeometryReader { geometry in
        let width = geometry.size.width
        VStack(spacing: 0) {
          title(for: article)
            .font(.system(size: width < 620 ? 32 : 34, weight: .semibold))
            .frame(width: columnWidth(in: width), alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.top, min(48, max(32, width * 0.06)))
            .padding(.bottom, 14)

          BlockNoteEditor(
            model: model, focusRequest: focusRequest, onFocusTitle: { titleFocused = true })
        }
      }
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
          prompt: Text("标题").foregroundStyle(PaperTheme.secondaryText)
        )
        .textFieldStyle(.plain)
        .focused($titleFocused)
        .accessibilityLabel("文章标题")
        .onSubmit { focusRequest += 1 }
      }
    }
    .foregroundStyle(PaperTheme.ink)
  }

  // paper.css uses the same viewport-relative column and reserves space for the block controls.
  private func columnWidth(in viewportWidth: CGFloat) -> CGFloat {
    let inset = min(58, max(50, viewportWidth * 0.08))
    return min(680, max(0, viewportWidth - 2 * inset))
  }
}
