import AppKit
import RedraftCore
import SwiftUI
import WebKit

@main
struct EditorInteractionTests {
  @MainActor static func main() throws {
    NSApplication.shared.setActivationPolicy(.prohibited)
    let model = try TestSupport.demoModel()
    let balcony = model.articles.first { $0.title == "阳台的一年" }!
    model.newArticle()
    let draft = model.currentArticle!.id
    let first = model.currentArticle!.blocks[0].id
    let host = NSHostingView(
      rootView: WorkspaceView(model: model).environment(
        \.documentImageResolver, DemoImageResolver()))
    host.sizingOptions = []
    let window = OffscreenTestWindow(
      contentRect: NSRect(x: -8000, y: -8000, width: 1080, height: 700), styleMask: [.titled],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    try window.waitForEditor(editable: true)
    try window.waitFor("First input must go to the body, not the optional title") {
      try window.js("document.activeElement?.classList.contains('ProseMirror')") as? Bool == true
    }
    try expect(window.web?.url?.isFileURL == true, "Writing must not require a server")
    let original = "院子里的薄荷长得非常非常慢。"
    _ = try window.js("document.execCommand('insertText',false,'\(original)')")
    try window.waitFor("Typed text did not reach the native session") {
      model.currentArticle?.blocks.first?.plainText == original
    }
    _ = try window.js("window.beforeProofreading = document.querySelector('.ProseMirror'); true")
    let proofread = ProofreadingEdit(
      articleID: draft, revisionID: model.currentArticle!.document.revisionID, blockID: first,
      paragraph: original, original: "非常非常慢", replacement: "很慢")
    model.proofreadingEditRequested.send(proofread)
    try window.waitFor("A proofreading change must commit through the active WebKit page") {
      model.currentArticle?.blocks.first?.plainText == "院子里的薄荷长得很慢。"
    }
    try window.waitFor("Applying a suggestion must return focus to the same editor") {
      try window.js("document.activeElement === window.beforeProofreading") as? Bool == true
    }
    _ = try window.js(
      "document.querySelector('.ProseMirror').dispatchEvent(new KeyboardEvent('keydown',{key:'z',code:'KeyZ',keyCode:90,metaKey:true,bubbles:true,cancelable:true}))"
    )
    try window.waitFor("Undo must restore the original paragraph in a single step") {
      model.currentArticle?.blocks.first?.plainText == original
    }
    model.proofreadingEditRequested.send(proofread)
    try expect(
      try window.js("document.querySelector('.ProseMirror').textContent.includes('\(original)')")
        as? Bool == true,
      "The old revision must not apply again after undo")
    try checkWindowControls(in: window, model: model, draft: draft)
    let revision = model.currentArticle!.document.revisionID
    model.renameArticle("薄荷手记")
    model.markBlock(first, instruction: "更简洁")
    try expect(
      model.currentArticle!.document.revisionID != revision, "Native metadata is versioned")
    // Native title/mark updates must not remount the DOM or discard the page's undo stack.
    _ = try window.js(
      "document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:'Enter',code:'Enter',keyCode:13,bubbles:true,cancelable:true}))"
    )
    _ = try window.js("document.execCommand('insertText',false,'第二段🪴')")
    try window.waitFor("Return did not create a second identifiable block") {
      model.currentArticle?.blocks.last?.plainText == "第二段🪴"
        && model.currentArticle?.blocks.count == 2
    }
    try expect(
      try window.js("document.activeElement === window.beforeProofreading") as? Bool == true,
      "Publishing a new paragraph must preserve the original focused editor and its undo history")
    _ = try window.js(
      "document.querySelector('.ProseMirror').dispatchEvent(new KeyboardEvent('keydown',{key:'z',code:'KeyZ',keyCode:90,metaKey:true,bubbles:true,cancelable:true}))"
    )
    try window.waitFor("BlockNote undo did not reach the article") {
      model.currentArticle?.blocks.last?.plainText != "第二段🪴"
    }
    _ = try window.js(
      "document.querySelector('.ProseMirror').dispatchEvent(new KeyboardEvent('keydown',{key:'z',code:'KeyZ',keyCode:90,metaKey:true,shiftKey:true,bubbles:true,cancelable:true}))"
    )
    try window.waitFor("Redo must restore both the original paragraph and new text before review") {
      model.currentArticle?.blocks.first?.plainText == original
        && model.currentArticle?.blocks.last?.plainText == "第二段🪴"
    }
    try checkTitleNavigation(in: window, title: "薄荷手记", firstParagraph: original)
    _ = try window.js("window.redraft.focus('end')")
    _ = try window.js(
      "document.querySelector('.ProseMirror').dispatchEvent(new CompositionEvent('compositionstart',{bubbles:true}))"
    )
    try window.waitFor("WebKit composition signal missing") { model.composingInEditor }
    guard case .failure(let pending) = try checkpoint(model, in: window) else {
      throw PaperTestFailure(message: "A save must not confirm an active IME candidate")
    }
    try expect(pending.localizedDescription.contains("确认正在输入的文字"), "Explain how to finish input")
    model.openArticle(balcony.id)
    try window.waitFor("Switching drafts must explain an unfinished candidate") {
      model.notice?.contains("确认正在输入的文字") == true
    }
    try expect(
      model.currentArticle?.id == draft, "An unfinished candidate keeps its writing surface")
    model.beginReview()
    try expect(!model.isEditorLocked, "A pending candidate must not be reviewed")
    _ = try window.js(
      """
      const capture = window.redraft.checkpoint;
      window.redraft.checkpoint = (token, id) => {
        window.redraft.checkpoint = capture;
        document.execCommand('insertText', false, '已确认');
        document.querySelector('.ProseMirror').dispatchEvent(new CompositionEvent('compositionend',{bubbles:true}));
        return capture(token, id);
      };
      true;
      """)
    try checkpoint(model, in: window).get()
    try expect(
      !model.composingInEditor
        && model.currentArticle?.blocks.last?.plainText.contains("已确认")
          == true,
      "Save must wait for newly confirmed composition text to reach the native article")
    let blockCountBeforeIMEEnter = model.currentArticle?.blocks.count ?? 0
    _ = try window.js(
      """
      (() => {
        const pm = document.querySelector('.ProseMirror');
        window.redraft.focus('end');
        pm.dispatchEvent(new CompositionEvent('compositionstart', { bubbles: true }));
        document.execCommand('insertText', false, '同行');
        pm.dispatchEvent(new CompositionEvent('compositionend', { bubbles: true, data: '同行' }));
        const ev = new KeyboardEvent('keydown', { key: 'Enter', code: 'Enter', keyCode: 229, bubbles: true, cancelable: true });
        Object.defineProperty(ev, 'keyCode', { value: 229 });
        pm.dispatchEvent(ev);
        return true;
      })()
      """)
    try window.waitFor("Confirming IME input with Enter must stay on the same paragraph") {
      !model.composingInEditor
        && model.currentArticle?.blocks.last?.plainText.contains("已确认同行") == true
    }
    try expect(
      model.currentArticle?.blocks.count == blockCountBeforeIMEEnter,
      "IME confirmation Enter must not split the paragraph into a new line")
    model.beginReview()
    try window.waitFor("Demo annotation did not target the saved paragraph") {
      model.currentArticle?.phase == .ready
    }
    try window.waitForEditor(editable: false)
    try expect(
      try window.js("!document.querySelector('.redraft-block-tools')") as? Bool == true,
      "Read-only review must hide block controls")
    model.enterReview()
    try expect(
      model.currentChange?.blockID == first, "Review must retain the BlockNote paragraph UUID")
    model.completeReview(acceptRemaining: true)
    try window.waitForEditor(editable: true)
    try window.waitFor("Accepted revision did not render back in BlockNote") {
      try (window.js("document.querySelector('.ProseMirror')?.textContent") as? String)?.contains(
        "薄荷长得非常慢") == true
    }
    model.openArticle(balcony.id)
    try window.waitFor("Mixed article must render the actual embedded table and local image") {
      try window.js(
        "!!document.querySelector('.ProseMirror table') && [...document.querySelectorAll('.ProseMirror img')].some(i=>i.complete && i.naturalWidth>0 && i.src.startsWith('redraft-image:'))"
      ) as? Bool == true
    }
    let images = EditorImages(resolver: DemoImageResolver())
    images.reset(to: balcony.blocks)
    let export = try MarkdownExport(article: balcony.document, images: images)
    let paths = String(decoding: try JSONEncoder().encode(export.paths), as: UTF8.self)
    guard let markdown = try window.js("window.redraft.markdown(\(paths))") as? String else {
      throw PaperTestFailure(message: "Missing Markdown export")
    }
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: parent) }
    let exported = try export.write(markdown, in: parent)
    let copy = try export.write(markdown, in: parent)
    let text = try String(contentsOf: exported.appendingPathComponent("稿件.md"), encoding: .utf8)
    try expect(
      exported != copy && !text.contains("redraft-image:") && !export.paths.isEmpty
        && export.paths.values.allSatisfy {
          text.contains($0)
            && FileManager.default.fileExists(atPath: exported.appendingPathComponent($0).path)
        },
      "Portable Markdown must reference the exported images without overwriting a previous export")
    // A replaced image can have a live undo handle that still identifies the old bitmap.
    var revised = balcony.document
    let pixel = Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+j4XoAAAAASUVORK5CYII="
    )!
    let index = revised.blocks.firstIndex { $0.image != nil }!
    let imageID = revised.blocks[index].id.uuidString.lowercased()
    revised.blocks[index].image = ImageContent(data: pixel)
    images.remember(revised.blocks)
    let replacement = try MarkdownExport(article: revised, images: images)
    let updatedFolder = try replacement.write(markdown, in: parent)
    let updatedFile = updatedFolder.appendingPathComponent(replacement.paths[imageID]!)
    let undoURL = URL(string: "redraft-image://asset/" + imageID)!
    try expect(
      images.data(for: undoURL) != pixel && (try Data(contentsOf: updatedFile)) == pixel,
      "Undo must keep the old image while export uses the replacement")
    let page = window.web
    model.openArticle(draft)
    try window.waitFor("Returning to an article must restore its adopted revision") {
      try (window.js("document.querySelector('.ProseMirror')?.textContent") as? String)?.contains(
        "薄荷长得非常慢") == true
    }
    try expect(
      window.web === page && model.state.sidebarVisible,
      "Switching drafts must retain the writing surface and the document list")
    // A second writer can publish while this page is showing an unconfirmed candidate.
    _ = try window.js(
      """
      window.beforeComposition = document.querySelector('.ProseMirror');
      window.beforeComposition.dispatchEvent(new CompositionEvent('compositionstart',{bubbles:true}));
      document.execCommand('insertText',false,'候选文字');
      """)
    try window.waitFor("Missing composition before external edit") { model.composingInEditor }
    let externalText = "另一窗口已经保存的正文。"
    TestSupport.replaceText(model, first, externalText)
    try window.waitFor("The authoritative session did not accept the other writer") {
      model.currentArticle?.blocks.first?.plainText == externalText
    }
    try expect(
      try window.js("window.beforeComposition === document.querySelector('.ProseMirror')") as? Bool
        == true,
      "A concurrent edit must wait for the IME to finish before replacing the writing surface")
    _ = try window.js(
      "window.beforeComposition.dispatchEvent(new CompositionEvent('compositionend',{bubbles:true}))"
    )
    try window.waitFor("A stale IME commit must restore the current article in the editor") {
      guard !model.composingInEditor, model.currentArticle?.blocks.first?.plainText == externalText
      else { return false }
      return try window.js(
        "document.querySelector('.ProseMirror').textContent.includes('\(externalText)')") as? Bool
        == true
    }
    let assets = EditorImages(resolver: BundleImageResolver())
    try expect(
      assets.stage("data:image/png;base64,Zm9v") == nil
        && assets.data(for: URL(fileURLWithPath: "/tmp/example.png")) == nil,
      "An image handle cannot introduce arbitrary files or non-image bytes")
    try writeInMarkdownFolder(in: window)
    print(
      "Real BlockNote window: title navigation, block tools, editing, IME, review, media, article switching and Markdown saving passed"
    )
  }

  @MainActor private static func checkWindowControls(
    in window: OffscreenTestWindow, model: WorkspaceViewModel, draft: UUID
  ) throws {
    func checkNewArticleButton() throws {
      try window.waitFor("Expected one New Article button in \(model.state.presentation)") {
        window.toolbar?.visibleItems?.filter { $0.label == "新建文章" }.count == 1
      }
    }

    let page = window.web
    try checkNewArticleButton()
    try expect(
      try window.js(
        """
        (() => {
          const p = document.querySelector('.bn-editor p');
          const r = p.getBoundingClientRect();
          return r.left === (innerWidth - 720) / 2 && r.top === 64 &&
            getComputedStyle(p).fontSize === '15px' && getComputedStyle(p).lineHeight === '24px';
        })()
        """) as? Bool == true,
      "The first line must start below the native title and use the writing column")
    model.showGallery()
    try window.waitFor("The gallery must not leave an invisible editor accepting keystrokes") {
      guard model.state.presentation == .gallery else { return false }
      return try window.js("!document.activeElement?.classList.contains('ProseMirror')") as? Bool
        == true
    }
    try checkNewArticleButton()
    model.openArticle(draft)
    try window.waitFor("Opening the same article must restore keyboard focus") {
      try window.js("document.activeElement === window.beforeProofreading") as? Bool == true
    }
    model.showList()
    try window.waitFor("The article list must fit beside the same editor") {
      model.state.presentation == .list && (window.web?.bounds.width ?? 0) < 700
    }
    try checkNewArticleButton()
    try window.waitFor("The list must let the text use a full column beside the block controls") {
      try window.js("document.querySelector('.bn-editor p').getBoundingClientRect().left === 48")
        as? Bool == true
    }
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction) { model.toggleAssistant() }
    try window.waitFor("The assistant must keep the same editor and article") {
      model.state.inspectorVisible && model.state.inspectorTab == .assistant
        && model.currentArticle?.id == draft && window.web === page
        && (window.web?.bounds.width ?? 0) > 700
    }
    try checkNewArticleButton()
    withTransaction(transaction) { model.toggleAssistant() }
    try window.waitFor("Closing the assistant must restore the list") {
      !model.state.inspectorVisible && model.state.presentation == .list
        && (window.web?.bounds.width ?? 0) < 700
    }
    model.state.presentation = .editor
    try window.waitFor("Returning to the manuscript must preserve focus and the original editor") {
      guard window.web === page, (window.web?.bounds.width ?? 0) > 800 else { return false }
      return try window.js("document.activeElement === window.beforeProofreading") as? Bool == true
    }
    _ = try window.js("window.redraft.focus('end')")
  }

  @MainActor private static func checkTitleNavigation(
    in window: OffscreenTestWindow, title: String, firstParagraph: String
  ) throws {
    _ = try window.js(
      """
      window.redraft.focus('start');
      document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{
        key:'ArrowUp',code:'ArrowUp',bubbles:true,cancelable:true
      }));
      """)
    try window.waitFor("Up at the start of the body must focus the native title") {
      (window.firstResponder as? NSTextView)?.string == title
    }
    guard let fieldEditor = window.firstResponder as? NSTextView,
      let enter = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)
    else { throw PaperTestFailure(message: "Missing native title field editor") }
    try expect(
      fieldEditor.selectedRange() == NSRange(location: (title as NSString).length, length: 0),
      "Focusing the native title must place the caret at the end without selecting all text")
    fieldEditor.setMarkedText(
      "x", selectedRange: NSRange(location: 1, length: 0),
      replacementRange: NSRange(location: NSNotFound, length: 0))
    fieldEditor.keyDown(with: enter)
    try expect(
      window.firstResponder === fieldEditor && !fieldEditor.hasMarkedText()
        && fieldEditor.selectedRange().length == 0,
      "Return during IME composition in the title must confirm without selecting text or leaving it"
    )
    fieldEditor.deleteBackward(nil)
    var selectedTextOnReturn = false
    let selectionObserver = NotificationCenter.default.addObserver(
      forName: NSTextView.didChangeSelectionNotification, object: fieldEditor, queue: nil
    ) { _ in
      MainActor.assumeIsolated {
        if fieldEditor.selectedRange().length > 0 { selectedTextOnReturn = true }
      }
    }
    defer { NotificationCenter.default.removeObserver(selectionObserver) }
    fieldEditor.keyDown(with: enter)
    try expect(
      !selectedTextOnReturn,
      "Return after finishing the title must not select all title text")
    try window.waitFor("Return in the title must move the caret to the first paragraph") {
      try window.js(
        """
        (() => {
          const editor = document.activeElement;
          const caret = window.getSelection();
          const first = editor?.querySelector('p');
          return editor?.classList.contains('ProseMirror') &&
            first?.textContent === '\(firstParagraph)' &&
            first.contains(caret.anchorNode) && caret.anchorOffset === 0;
        })()
        """) as? Bool == true
    }
  }

  @MainActor private static func writeInMarkdownFolder(in window: OffscreenTestWindow) throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let originalFile = folder.appendingPathComponent("第一篇.md")
    try "# 第一篇\n\n第一篇正文。\n".write(to: originalFile, atomically: true, encoding: .utf8)
    try "# 第二篇\n\n第二篇正文。\n".write(
      to: folder.appendingPathComponent("第二篇.md"), atomically: true, encoding: .utf8)
    let model = try WorkspaceViewModel(
      store: WorkspaceStore(libraryAt: folder), reviewProvider: NoReviewProvider())
    model.selectArticle(model.articles.first { $0.title == "第一篇" }!.id)
    let host = NSHostingView(rootView: WorkspaceView(model: model))
    host.sizingOptions = []
    window.contentView = host
    try window.waitForEditor(editable: true)
    _ = try window.js("document.execCommand('insertText', false, '刚写下的内容。')")
    model.openArticle(model.articles.first { $0.title == "第二篇" }!.id)
    try window.waitFor("Switching did not render the next Markdown article") {
      try window.js("document.querySelector('.ProseMirror').textContent.includes('第二篇正文')") as? Bool
        == true
    }
    try window.waitFor("Fresh input did not reach the previous file after switching") {
      try String(contentsOf: originalFile, encoding: .utf8).contains("刚写下的内容。")
    }

    let previous = model.currentArticle?.id
    model.createArticle()
    try window.waitFor("A new draft must start in the same writing surface") {
      guard model.currentArticle?.id != previous, model.state.sidebarVisible else { return false }
      return try window.js(
        "document.activeElement?.classList.contains('ProseMirror') && !document.activeElement.textContent"
      ) as? Bool == true
    }
    _ = try window.js("document.execCommand('insertText', false, '新稿落笔。')")
    model.saveWriting()
    try window.waitFor("A newly written document did not appear and save to Markdown") {
      guard model.currentSaveStatus == .saved, let file = model.articleLocation,
        model.filteredArticles.contains(where: { $0.displayTitle == "新稿落笔。" })
      else { return false }
      return try String(contentsOf: file, encoding: .utf8).contains("新稿落笔。")
    }
    try checkBlockTools(model, in: window)

    let ideaID = UUID()
    let idea = "灵感第一段\n第二段🪴"
    func openIdea(allowCreation: Bool) throws {
      var result: Result<Void, any Error>?
      Task { @MainActor in
        do {
          try await model.openIdeaDraft(id: ideaID, text: idea, allowCreation: allowCreation)
          result = .success(())
        } catch {
          result = .failure(error)
        }
      }
      try window.waitFor("Opening an idea draft did not finish") { result != nil }
      try result?.get()
      try window.waitFor("The editor did not focus the last paragraph of the idea draft") {
        try window.js(
          """
          document.activeElement?.classList.contains('ProseMirror') && (() => {
            const p = [...document.activeElement.querySelectorAll('p')].at(-1);
            const sel = window.getSelection();
            return p?.textContent === '第二段🪴' && sel?.anchorNode?.parentElement === p &&
              sel.anchorOffset === p.textContent.length;
          })()
          """) as? Bool == true
      }
    }
    try openIdea(allowCreation: true)
    _ = try window.js(
      "getSelection().collapse(document.activeElement.querySelector('p').firstChild, 0)")
    try openIdea(allowCreation: false)
    _ = try window.js("document.execCommand('insertText', false, '接着写。')")
    try window.waitFor("New text should append to the linked draft") {
      model.currentArticle?.id == ideaID
        && model.currentArticle?.blocks.last?.plainText == "第二段🪴接着写。"
    }
  }

  @MainActor private static func checkBlockTools(
    _ model: WorkspaceViewModel, in window: OffscreenTestWindow
  ) throws {
    _ = try window.js(
      """
      (() => {
        const line = document.querySelector('.ProseMirror p');
        const rect = line.getBoundingClientRect();
        line.dispatchEvent(new MouseEvent('mousemove', {
          bubbles:true,clientX:rect.left+5,clientY:rect.top+5
        }));
      })();
      """)
    try window.waitFor("The first paragraph must expose the add block button") {
      try window.js("!!document.querySelector('[aria-label=\"添加块\"]')") as? Bool == true
    }
    _ = try window.js("document.querySelector('[aria-label=\"添加块\"]').click()")
    let headingOption = """
      document.querySelector('[role="listbox"][aria-orientation="horizontal"] [role="option"][aria-label="二级标题"]')
      """
    try window.waitFor("Add must open the block choices") {
      try window.js("Boolean(\(headingOption))") as? Bool == true
    }
    _ = try window.js("(\(headingOption)).click()")
    try window.waitFor("Choosing the heading must create a level-two block") {
      model.currentArticle?.blocks.last?.text.paragraphStyle.kind == .heading(level: 2)
    }
    try window.waitFor("Choosing the heading must return focus to the body") {
      try window.js("document.activeElement?.classList.contains('ProseMirror')") as? Bool == true
    }
    _ = try window.js("document.execCommand('insertText',false,'段落结构')")
    try window.waitFor("Inserting a heading must commit its type and text to the article") {
      guard let heading = model.currentArticle?.blocks.last else { return false }
      return heading.text.paragraphStyle.kind == .heading(level: 2) && heading.plainText == "段落结构"
    }
    _ = try window.js(
      """
      document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{
        key:'F10',code:'F10',shiftKey:true,bubbles:true,cancelable:true
      }));
      """)
    try window.waitFor("Shift-F10 must open operations for the heading") {
      try window.js(
        "[...document.querySelectorAll('[role=menuitem]')].some(item => item.textContent === '上移块')"
      ) as? Bool == true
    }
    _ = try window.js(
      "[...document.querySelectorAll('[role=menuitem]')].find(item => item.textContent === '上移块').click()"
    )
    try window.waitFor("Moving a block must reach the native document") {
      model.currentArticle?.blocks.first?.plainText == "段落结构"
    }
    _ = try window.js(
      "document.querySelector('.ProseMirror').dispatchEvent(new KeyboardEvent('keydown',{key:'z',code:'KeyZ',keyCode:90,metaKey:true,bubbles:true,cancelable:true}))"
    )
    try window.waitFor("One undo must restore the heading's old position") {
      model.currentArticle?.blocks.last?.plainText == "段落结构"
    }
    model.saveWriting()
    try window.waitFor("The restored heading must be written to disk as Markdown") {
      guard model.currentSaveStatus == .saved, let file = model.articleLocation else {
        return false
      }
      return try String(contentsOf: file, encoding: .utf8).contains("## 段落结构")
    }
  }

  @MainActor private static func checkpoint(
    _ model: WorkspaceViewModel, in window: OffscreenTestWindow
  ) throws -> Result<Void, any Error> {
    guard let checkpoint = model.editorCheckpoint else {
      throw PaperTestFailure(message: "The live editor did not register its save checkpoint")
    }
    var result: Result<Void, any Error>?
    Task { @MainActor in
      do {
        try await checkpoint()
        result = .success(())
      } catch {
        result = .failure(error)
      }
    }
    try window.waitFor("The native save checkpoint did not finish") { result != nil }
    return result!
  }

  private static func expect(_ test: Bool, _ message: String) throws {
    if !test { throw PaperTestFailure(message: message) }
  }
}
