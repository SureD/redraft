import RedraftCore
import SwiftUI

struct WritingView: View {
  @ObservedObject var model: WorkspaceViewModel
  @State private var focusRequest = 0

  var body: some View {
    if let article = model.currentArticle {
      GeometryReader { geometry in
        VStack(spacing: 0) {
          title(for: article)
            .frame(width: columnWidth(in: geometry.size.width), alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(.top, 36)
            .padding(.bottom, 16)

          BlockNoteEditor(model: model, focusRequest: focusRequest)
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
        .accessibilityLabel("文章标题")
        .onSubmit { focusRequest += 1 }
      }
    }
    .font(.system(size: 30, weight: .semibold))
    .foregroundStyle(PaperTheme.ink)
  }

  // The bundled editor's paper.css uses the same viewport-relative column.
  private func columnWidth(in viewportWidth: CGFloat) -> CGFloat {
    let inset = min(48, max(40, viewportWidth * 0.08))
    return min(640, max(0, viewportWidth - 2 * inset))
  }
}
