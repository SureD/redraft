import RedraftCore
import SwiftUI

struct ManuscriptRevisionSheet: View {
  @ObservedObject var model: WorkspaceViewModel
  let preview: ManuscriptRevisionPreview
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("修订稿预览").font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        Text(preview.corrections.isEmpty ? "正文无修改" : "修订 \(preview.corrections.count) 处")
          .font(.callout).foregroundStyle(PaperTheme.secondaryText)
      }
      .padding(.horizontal, 24).frame(height: 48)
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          Text(verbatim: preview.article.title.isEmpty ? "未命名文章" : preview.article.title)
            .font(.title.weight(.semibold)).accessibilityAddTraits(.isHeader)
          VStack(alignment: .leading, spacing: 5) {
            Text("内容摘要").font(.caption.weight(.semibold))
              .foregroundStyle(PaperTheme.secondaryText).accessibilityAddTraits(.isHeader)
            Text(verbatim: preview.summary).font(.callout).lineSpacing(3)
          }
          Divider()
          ForEach(preview.article.blocks) { block in
            SnapshotBlockView(block: block)
          }
          if !preview.corrections.isEmpty {
            Divider()
            DisclosureGroup("核对修改（\(preview.corrections.count)）") {
              ForEach(Array(preview.corrections.enumerated()), id: \.offset) { _, change in
                VStack(alignment: .leading, spacing: 4) {
                  comparison("原文", change.quote, color: PaperTheme.deletion)
                  comparison("修订", change.replacement, color: PaperTheme.insertion)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
              }
            }
            .font(.callout)
          }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 34).padding(.vertical, 24)
      }
      .background(PaperTheme.paper)
      Divider()
      footer
    }
    .frame(width: 680, height: 448)
    .foregroundStyle(PaperTheme.ink).tint(PaperTheme.accent)
    .background(PaperTheme.reviewSurface)
  }

  private func comparison(_ label: String, _ value: String, color: Color) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(label).font(.caption.weight(.medium)).foregroundStyle(color)
      Text(verbatim: value.isEmpty ? "（删除）" : value)
    }
  }

  private var footer: some View {
    let saved = model.isSavedManuscriptRevision(preview)
    let isCurrent = model.manuscriptRevision?.id == preview.id
    return HStack(spacing: 12) {
      if !isCurrent {
        Text("原稿已更新，请查看最新修订稿。").font(.callout)
          .foregroundStyle(PaperTheme.secondaryText)
      } else if saved {
        Text("已另存为新文章").font(.callout).foregroundStyle(PaperTheme.secondaryText)
      }
      Spacer()
      if preview.corrections.isEmpty {
        Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
          .onExitCommand { dismiss() }
      } else {
        Button(saved ? "关闭" : "取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Button(saved ? "打开修订稿" : "另存为新文章") {
          model.saveManuscriptRevision(preview)
          if saved { dismiss() }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(!isCurrent)
      }
    }.padding(.horizontal, 24).padding(.vertical, 12)
  }
}
