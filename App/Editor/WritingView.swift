import AppKit
import RedraftCore
import SwiftUI

struct WritingView: View {
  @ObservedObject var model: WorkspaceViewModel
  @State private var headerOffset: CGFloat = 0
  @State private var focusRequest = 0
  @State private var titleFocusRequest = 0

  var body: some View {
    if let article = model.currentArticle {
      BlockNoteEditor(
        model: model, focusRequest: focusRequest, onFocusTitle: { titleFocusRequest += 1 },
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
        TitleField(
          articleID: article.id,
          text: article.title,
          isDisabled: model.state.presentation == .gallery,
          focusRequest: titleFocusRequest,
          onChange: { id, value in
            if model.currentArticle?.id == id { model.renameArticle(value) }
          },
          onSubmit: { focusRequest += 1 }
        )
      }
    }
    .foregroundStyle(PaperTheme.ink)
  }
}

/// Native single-line title editor that places the caret without auto-selecting all text on focus
/// or Return, and keeps IME composition separate from submitting into the body.
private struct TitleField: NSViewRepresentable {
  let articleID: UUID
  let text: String
  let isDisabled: Bool
  let focusRequest: Int
  let onChange: (UUID, String) -> Void
  let onSubmit: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(
      articleID: articleID, focusRequest: focusRequest, onChange: onChange, onSubmit: onSubmit)
  }

  func makeNSView(context: Context) -> ManuscriptTitleField {
    let field = ManuscriptTitleField()
    let font = NSFont.systemFont(ofSize: 24, weight: .bold)
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.font = font
    field.textColor = PaperTheme.textColor
    field.placeholderAttributedString = NSAttributedString(
      string: "标题",
      attributes: [.font: font, .foregroundColor: NSColor.tertiaryLabelColor])
    field.usesSingleLineMode = true
    field.cell?.isScrollable = true
    field.cell?.wraps = false
    field.cell?.lineBreakMode = .byClipping
    field.setContentHuggingPriority(.defaultLow, for: .horizontal)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    field.setAccessibilityLabel("文章标题")
    field.delegate = context.coordinator
    field.stringValue = text
    field.isEnabled = !isDisabled
    return field
  }

  func updateNSView(_ field: ManuscriptTitleField, context: Context) {
    let coordinator = context.coordinator
    let articleChanged = coordinator.articleID != articleID
    coordinator.articleID = articleID
    coordinator.onChange = onChange
    coordinator.onSubmit = onSubmit
    field.isEnabled = !isDisabled
    if isDisabled, field.currentEditor() != nil {
      field.window?.makeFirstResponder(nil)
    }
    if articleChanged {
      coordinator.wasComposing = false
      coordinator.lastCompositionEndEvent = nil
      if field.stringValue != text {
        field.stringValue = text
        field.collapseSelectionToEnd()
      }
    } else if let editor = field.currentEditor() as? NSTextView {
      if !editor.hasMarkedText(), field.stringValue != text {
        field.stringValue = text
        field.collapseSelectionToEnd()
      }
    } else if field.stringValue != text {
      field.stringValue = text
    }
    if focusRequest != coordinator.lastFocusRequest {
      coordinator.lastFocusRequest = focusRequest
      if !isDisabled {
        field.window?.makeFirstResponder(field)
        field.collapseSelectionToEnd()
      }
    }
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize, nsView: ManuscriptTitleField, context: Context
  ) -> CGSize? {
    let intrinsic = nsView.intrinsicContentSize
    return CGSize(width: proposal.width ?? intrinsic.width, height: intrinsic.height)
  }

  @MainActor
  final class Coordinator: NSObject, NSTextFieldDelegate {
    var articleID: UUID
    var lastFocusRequest: Int
    var onChange: (UUID, String) -> Void
    var onSubmit: () -> Void
    var wasComposing = false
    var lastCompositionEndEvent: NSEvent?

    init(
      articleID: UUID, focusRequest: Int, onChange: @escaping (UUID, String) -> Void,
      onSubmit: @escaping () -> Void
    ) {
      self.articleID = articleID
      lastFocusRequest = focusRequest
      self.onChange = onChange
      self.onSubmit = onSubmit
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() {
        wasComposing = true
        return
      }
      if wasComposing {
        wasComposing = false
        lastCompositionEndEvent = NSApp.currentEvent
      }
      onChange(articleID, field.stringValue)
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      wasComposing = false
      lastCompositionEndEvent = nil
      onChange(articleID, field.stringValue)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector)
      -> Bool
    {
      switch commandSelector {
      case #selector(NSResponder.insertNewline(_:)),
        #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
        if textView.hasMarkedText() {
          textView.unmarkText()
          wasComposing = false
          lastCompositionEndEvent = nil
          if let field = control as? NSTextField { onChange(articleID, field.stringValue) }
          return true
        }
        if let event = NSApp.currentEvent, event === lastCompositionEndEvent {
          lastCompositionEndEvent = nil
          return true
        }
        lastCompositionEndEvent = nil
        if let field = control as? NSTextField { onChange(articleID, field.stringValue) }
        onSubmit()
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        return !textView.hasMarkedText()
      default:
        return false
      }
    }
  }
}

private final class ManuscriptTitleField: NSTextField {
  override func becomeFirstResponder() -> Bool {
    let accepted = super.becomeFirstResponder()
    if accepted { collapseSelectionToEnd() }
    return accepted
  }

  func collapseSelectionToEnd() {
    guard let editor = currentEditor() as? NSTextView else { return }
    let end = (editor.string as NSString).length
    editor.setSelectedRange(NSRange(location: end, length: 0))
  }
}
