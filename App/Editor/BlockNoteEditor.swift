import Combine
import Foundation
import RedraftCore
import SwiftUI
import WebKit

/// The bundled page owns the live selection, composition and undo stack, not the article library.
struct BlockNoteEditor: NSViewRepresentable {
  @ObservedObject var model: WorkspaceViewModel
  let focusRequest: Int
  let onFocusTitle: () -> Void
  let onHeaderScroll: (CGFloat) -> Void
  @Environment(\.documentImageResolver) private var imageResolver

  func makeCoordinator() -> Coordinator { Coordinator(model: model, resolver: imageResolver) }

  func makeNSView(context: Context) -> WKWebView {
    let bridge = context.coordinator
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .nonPersistent()
    config.preferences.javaScriptCanOpenWindowsAutomatically = false
    config.setURLSchemeHandler(bridge.images, forURLScheme: "redraft-image")
    config.userContentController.add(bridge, name: "redraft")
    config.userContentController.addScriptMessageHandler(
      bridge, contentWorld: .page, name: "redraftImage")
    let web = WKWebView(frame: .zero, configuration: config)
    web.navigationDelegate = bridge
    web.uiDelegate = bridge
    web.setAccessibilityLabel("文章正文")
    web.underPageBackgroundColor = NSColor(PaperTheme.paper)
    bridge.web = web
    bridge.load()
    return web
  }

  func updateNSView(_ web: WKWebView, context: Context) {
    context.coordinator.onFocusTitle = onFocusTitle
    context.coordinator.onHeaderScroll = onHeaderScroll
    context.coordinator.synchronize(focusRequest: focusRequest)
  }

  static func dismantleNSView(_ web: WKWebView, coordinator: Coordinator) {
    web.configuration.userContentController.removeAllScriptMessageHandlers()
    web.stopLoading()
    coordinator.detach()
  }

  @MainActor
  final class Coordinator: NSObject, WKScriptMessageHandler, WKScriptMessageHandlerWithReply,
    WKNavigationDelegate, WKUIDelegate
  {
    private enum CheckpointError: LocalizedError {
      case composing, importing, inProgress, unsynchronized

      var errorDescription: String? {
        switch self {
        case .composing: "请先确认正在输入的文字，再试一次。"
        case .importing: "图片还在导入，请等它出现在正文后再试一次。"
        case .inProgress: "正在同步正文，请稍后再试。"
        case .unsynchronized: "未能确认最新正文已同步，请检查当前稿件后再试。"
        }
      }
    }

    private struct Checkpoint {
      let id: String
      let token: String
      let articleID: UUID
      let continuation: CheckedContinuation<Void, any Error>
      let timeout: Task<Void, Never>
    }

    let model: WorkspaceViewModel
    let images: EditorImages
    var onFocusTitle: () -> Void = {}
    var onHeaderScroll: (CGFloat) -> Void = { _ in }
    weak var web: WKWebView?
    private let entry = Bundle.main.url(
      forResource: "index", withExtension: "html", subdirectory: "dist")?
      .resolvingSymlinksInPath()
    private var ready = false
    private var browsing = false
    private var committingPageChange = false
    private var recoveredProcess = false
    private var needsReload = false
    private var token = UUID().uuidString
    // A page can have queued changes that native has not accepted yet.
    private var pageVersion = 0
    private var base: Article?
    private var editable: Bool?
    private var highlighted: UUID?
    private var lastAgentLocationRequest = 0
    private var lastFocusRequest = 0
    private var lastIdeaDraftFocusRequest: UUID?
    private var exportSubscription: AnyCancellable?
    private var proofreadingSubscription: AnyCancellable?
    private var proofreading: (id: String, edit: ProofreadingEdit)?
    private var pendingCheckpoint: Checkpoint?

    init(model: WorkspaceViewModel, resolver: any DocumentImageResolving) {
      self.model = model
      images = EditorImages(resolver: resolver)
      super.init()
      exportSubscription = model.exportMarkdown.sink { [weak self] in
        Task { @MainActor in await self?.export() }
      }
      proofreadingSubscription = model.proofreadingEditRequested.sink { [weak self] edit in
        self?.applyProofreading(edit)
      }
      model.editorCheckpoint = { [weak self] in
        guard let self, web != nil, ready || recoveredProcess else { return }
        try await checkpoint()
      }
    }

    private func applyProofreading(_ edit: ProofreadingEdit) {
      if proofreading?.edit == edit { return }
      guard proofreading == nil, ready, let web, isEntry(web.url), !model.isEditorLocked,
        !model.composingInEditor, let article = model.currentArticle?.document,
        article.id == edit.articleID, article.revisionID == edit.revisionID,
        base?.id == article.id, base?.blocks == article.blocks,
        let block = article.blocks.first(where: { $0.id == edit.blockID }), block.kind == .text,
        block.plainText.utf8.elementsEqual(edit.paragraph.utf8)
      else {
        model.proofreadingEditFinished(edit, applied: false)
        return
      }
      let id = UUID().uuidString
      proofreading = (id, edit)
      let payload: [String: Any] = [
        "requestID": id, "token": token, "version": pageVersion,
        "blockID": edit.blockID.uuidString.lowercased(), "paragraph": edit.paragraph,
        "original": edit.original, "replacement": edit.replacement,
      ]
      web.callAsyncJavaScript(
        "return window.redraft.applyProofreading(payload)", arguments: ["payload": payload],
        in: nil, in: .page
      ) { [weak self] result in
        if case .success(let value) = result, value as? Bool == true { return }
        self?.finishProofreading(id, applied: false)
      }
    }

    private func finishProofreading(_ id: String, applied: Bool) {
      guard let proofreading, proofreading.id == id else { return }
      self.proofreading = nil
      if applied, let web {
        web.window?.makeFirstResponder(web)
        call("window.redraft.focus()")
      }
      Task { @MainActor [model] in
        model.proofreadingEditFinished(proofreading.edit, applied: applied)
      }
    }

    private func cancelProofreading() {
      if let proofreading { finishProofreading(proofreading.id, applied: false) }
    }

    private func checkpoint() async throws {
      try Task.checkCancellation()
      guard pendingCheckpoint == nil else { throw CheckpointError.inProgress }
      guard ready, !needsReload, let web, isEntry(web.url), let articleID = base?.id,
        articleID == model.currentArticle?.id
      else { throw CheckpointError.unsynchronized }
      let id = UUID().uuidString
      let generation = token
      try await withCheckedThrowingContinuation { continuation in
        let timeout = Task { @MainActor [weak self] in
          do { try await Task.sleep(for: .seconds(2)) } catch { return }
          self?.finishCheckpoint(id, error: .unsynchronized)
        }
        pendingCheckpoint = Checkpoint(
          id: id, token: generation, articleID: articleID, continuation: continuation,
          timeout: timeout)
        web.callAsyncJavaScript(
          "return await window.redraft.checkpoint(token, id)",
          arguments: ["token": generation, "id": id], in: nil, in: .page
        ) { [weak self] result in
          if case .success(let value) = result, value as? Bool == true { return }
          self?.finishCheckpoint(id, error: .unsynchronized)
        }
      }
      try Task.checkCancellation()
      // Resuming the continuation yields to other main-actor work, including article switches.
      guard ready, !needsReload, generation == token, web === self.web, base?.id == articleID,
        model.currentArticle?.id == articleID
      else { throw CheckpointError.unsynchronized }
      if model.composingInEditor { throw CheckpointError.composing }
    }

    private func receiveCheckpoint(_ body: [String: Any]) {
      guard let checkpoint = pendingCheckpoint, body["id"] as? String == checkpoint.id else {
        return
      }
      guard body["token"] as? String == checkpoint.token, token == checkpoint.token,
        ready, !needsReload, let base, let current = model.currentArticle?.document,
        base.id == checkpoint.articleID, current.id == checkpoint.articleID,
        base.blocks == current.blocks, body["version"] as? Int == pageVersion
      else {
        finishCheckpoint(checkpoint.id, error: .unsynchronized)
        return
      }
      switch body["status"] as? String {
      case "ready": finishCheckpoint(checkpoint.id)
      case "composing": finishCheckpoint(checkpoint.id, error: .composing)
      case "importing": finishCheckpoint(checkpoint.id, error: .importing)
      default: finishCheckpoint(checkpoint.id, error: .unsynchronized)
      }
    }

    private func finishCheckpoint(_ id: String, error: CheckpointError? = nil) {
      guard let checkpoint = pendingCheckpoint, checkpoint.id == id else { return }
      pendingCheckpoint = nil
      checkpoint.timeout.cancel()
      if let error {
        checkpoint.continuation.resume(throwing: error)
      } else {
        checkpoint.continuation.resume()
      }
    }

    private func invalidateCheckpoint() {
      if let id = pendingCheckpoint?.id { finishCheckpoint(id, error: .unsynchronized) }
    }

    private func export() async {
      do {
        try await checkpoint()
        guard let web, let window = web.window, let article = model.currentArticle?.document else {
          throw CheckpointError.unsynchronized
        }
        let snapshot = try MarkdownExport(article: article, images: images)
        let value = try await web.callAsyncJavaScript(
          "return window.redraft.markdown(paths)", arguments: ["paths": snapshot.paths],
          contentWorld: .page)
        guard let text = value as? String,
          model.currentArticle?.document.revisionID == article.revisionID
        else {
          model.showNotice("稿件已变化，请重新导出。")
          return
        }
        let panel = NSOpenPanel()
        panel.message = "选择保存位置。Redraft 会新建文件夹，存放稿件.md 和本地图片。"
        panel.prompt = "导出"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        guard await panel.beginSheetModal(for: window) == .OK, let parent = panel.url else {
          return
        }
        let folder = try snapshot.write(text, in: parent)
        model.showNotice("已导出到「\(folder.lastPathComponent)」。")
      } catch { model.showNotice("导出失败：\(error.localizedDescription)") }
    }

    func load() {
      guard let entry else {
        Task { @MainActor in model.showNotice("缺少随应用发布的写作资源，请重新构建 Redraft。") }
        return
      }
      web?.loadFileURL(entry, allowingReadAccessTo: entry.deletingLastPathComponent())
    }

    func detach() {
      invalidateCheckpoint()
      web = nil
      ready = false
      proofreadingSubscription?.cancel()
      cancelProofreading()
      model.composingInEditor = false
    }

    private func call(_ script: String, _ arguments: [String: Any] = [:]) {
      let generation = token
      web?.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .page) {
        [weak self] result in
        guard let self, web != nil, generation == token, case .failure(let error) = result else {
          return
        }
        model.showNotice("写作界面未能完成操作：\(error.localizedDescription)")
      }
    }

    func synchronize(focusRequest: Int? = nil) {
      // Publishing the session can synchronously refresh SwiftUI before the new base is recorded.
      guard ready, !committingPageChange, let article = model.currentArticle?.document else {
        return
      }
      let returning = browsing && model.state.presentation != .gallery
      let hide = model.state.presentation == .gallery
      if hide && !browsing {
        // Opacity alone leaves an invisible, editable first responder behind the gallery.
        if let web, let first = web.window?.firstResponder as? NSView,
          first === web || first.isDescendant(of: web)
        {
          web.window?.makeFirstResponder(nil)
        }
        call("document.activeElement?.blur()")
      }
      browsing = hide
      let newArticle = base?.id != article.id
      let canWrite = !model.isEditorLocked
      let ideaFocus = model.ideaDraftFocusRequest
      let focusAtEnd =
        canWrite && model.state.sheet == nil && ideaFocus?.articleID == article.id
        && ideaFocus?.id != lastIdeaDraftFocusRequest
      var reopened = false
      if newArticle || needsReload
        || (base?.revisionID != article.revisionID && base?.blocks != article.blocks)
      {
        // Do not tear the candidate window out from under the author. Its stale commit is rejected below.
        if !newArticle && model.composingInEditor { return }
        do {
          let blocks = try JSONSerialization.jsonObject(
            with: BlockNoteDocument.encode(article.blocks))
          invalidateCheckpoint()
          cancelProofreading()
          token = UUID().uuidString
          pageVersion = 0
          model.composingInEditor = false
          base = article
          needsReload = false
          images.reset(to: article.blocks)
          editable = canWrite
          highlighted = nil
          let focus =
            !browsing
            && (focusAtEnd || (canWrite && (newArticle || returning) && model.state.sheet == nil))
          if focus { web?.window?.makeFirstResponder(web) }
          call(
            "window.redraft.open(payload)",
            [
              "payload": [
                "token": token, "blocks": blocks, "editable": canWrite, "focus": focus,
                "focusAtEnd": focusAtEnd, "headerHeight": WorkspaceLayout.headerHeight,
              ]
            ])
          reopened = true
        } catch {
          model.showNotice("无法打开这份正文：\(error.localizedDescription)")
          return
        }
      } else {
        // Title, marks and review decisions change outside the editor, without changing its undo history.
        base = article
      }
      let targetedBlock =
        model.state.inspectorTab == .assistant
        ? model.agentLocatedBlockID : model.state.selectedBlockID
      let highlight = model.state.inspectorVisible ? targetedBlock : nil
      let reveal =
        model.state.inspectorVisible && model.state.inspectorTab == .assistant
        && highlight != nil && lastAgentLocationRequest != model.agent.locationRequest
      lastAgentLocationRequest = model.agent.locationRequest
      if editable != canWrite || highlighted != highlight || reveal {
        editable = canWrite
        highlighted = highlight
        call(
          "window.redraft.configure(payload)",
          [
            "payload": [
              "editable": canWrite,
              "reveal": reveal,
              "highlight": highlight?.uuidString.lowercased() as Any? ?? NSNull(),
            ]
          ])
      }
      guard !browsing else { return }
      if focusAtEnd {
        lastIdeaDraftFocusRequest = ideaFocus?.id
        if !reopened {
          web?.window?.makeFirstResponder(web)
          call("window.redraft.focus('end')")
        }
      } else if returning, !reopened, canWrite, model.state.sheet == nil {
        web?.window?.makeFirstResponder(web)
        call("window.redraft.focus()")
      } else if let focusRequest, focusRequest != lastFocusRequest {
        lastFocusRequest = focusRequest
        if canWrite {
          web?.window?.makeFirstResponder(web)
          call("window.redraft.focus('start')")
        }
      }
    }

    private func isEntry(_ url: URL?) -> Bool {
      guard let url, let entry, url.isFileURL else { return false }
      return url.resolvingSymlinksInPath().standardizedFileURL == entry.standardizedFileURL
    }

    private func trusted(_ message: WKScriptMessage) -> Bool {
      message.webView === web && message.frameInfo.isMainFrame
        && isEntry(message.frameInfo.request.url)
    }

    func userContentController(
      _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) {
      guard trusted(message), let body = message.body as? [String: Any],
        let kind = body["kind"] as? String
      else { return }
      if kind == "ready" {
        invalidateCheckpoint()
        ready = true
        base = nil
        synchronize()
        return
      }
      if kind == "checkpoint" {
        receiveCheckpoint(body)
        return
      }
      guard body["token"] as? String == token, let base, base.id == model.currentArticle?.id else {
        return
      }
      switch kind {
      case "headerScroll":
        if let offset = body["offset"] as? CGFloat { onHeaderScroll(offset) }
      case "focusTitle":
        guard !model.isEditorLocked, !model.composingInEditor, model.state.sheet == nil else {
          return
        }
        onFocusTitle()
      case "composition":
        model.composingInEditor = body["active"] as? Bool == true
        if !model.composingInEditor { synchronize() }
      case "selection":
        guard let rawID = body["id"] as? String, let id = UUID(uuidString: rawID) else { return }
        if let location = body["location"] as? Int, let length = body["length"] as? Int {
          model.updateSelection(blockID: id, range: NSRange(location: location, length: length))
        } else {
          model.selectBlock(id)
          if model.state.selectedBlockID == id
            && model.state.selectedRange != NSRange(location: 0, length: 0)
          {
            model.state.selectedRange = NSRange(location: 0, length: 0)
          }
        }
      case "change":
        let proofreadingID = body["proofreadingID"] as? String
        var applied = false
        defer {
          if let proofreadingID { finishProofreading(proofreadingID, applied: applied) }
        }
        guard !model.isEditorLocked, let current = model.currentArticle?.document,
          base.revisionID == current.revisionID || base.blocks == current.blocks,
          let version = body["version"] as? Int, version == pageVersion + 1
        else {
          model.showNotice("稿件已更新，未用旧的输入覆盖原文。")
          needsReload = true
          synchronize()
          return
        }
        if let proofreadingID {
          guard let proofreading, proofreading.id == proofreadingID,
            proofreading.edit.revisionID == current.revisionID, !model.composingInEditor
          else {
            needsReload = true
            synchronize()
            return
          }
        }
        do {
          guard let blocks = body["blocks"] as? [[String: Any]] else {
            throw EditingError.invalidDocument
          }
          let next = try BlockNoteDocument.decode(
            JSONSerialization.data(withJSONObject: blocks), previous: current.blocks,
            imageData: images.data(for:))
          committingPageChange = true
          defer { committingPageChange = false }
          guard model.commitEditorBlocks(next, articleID: current.id, basedOn: current.revisionID)
          else { throw EditingError.invalidDocument }
          pageVersion = version
          self.base = model.currentArticle?.document
          images.remember(next)
          applied = true
        } catch {
          model.showNotice("这次编辑无法保存，已恢复最近一次有效的正文：\(error.localizedDescription)")
          needsReload = true
          synchronize()
        }
      case "error": model.showNotice(body["message"] as? String ?? "写作界面遇到了问题")
      default: break
      }
    }

    func userContentController(
      _ controller: WKUserContentController, didReceive message: WKScriptMessage,
      replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void
    ) {
      guard trusted(message), let body = message.body as? [String: Any],
        body["token"] as? String == token,
        base?.id == model.currentArticle?.id, !model.isEditorLocked,
        let input = body["dataURL"] as? String,
        let url = images.stage(input)
      else {
        replyHandler(nil, "不能在此稿插入该图片（支持 PNG、JPEG、GIF、WebP，最大 12 MiB）。")
        return
      }
      replyHandler(url.absoluteString, nil)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async
      -> WKNavigationActionPolicy
    {
      action.targetFrame?.isMainFrame == true && isEntry(action.request.url)
        && action.navigationType != .linkActivated ? .allow : .cancel
    }

    func webView(
      _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
      initiatedByFrame frame: WKFrameInfo
    ) async -> [URL]? {
      guard frame.isMainFrame, isEntry(frame.request.url), !model.isEditorLocked,
        let window = webView.window
      else { return nil }
      let panel = NSOpenPanel()
      panel.allowedContentTypes = [.png, .jpeg, .gif, .webP]
      panel.allowsMultipleSelection = parameters.allowsMultipleSelection
      panel.canChooseDirectories = false
      return await panel.beginSheetModal(for: window) == .OK ? panel.urls : nil
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
      invalidateCheckpoint()
      ready = false
      base = nil
      cancelProofreading()
      model.composingInEditor = false
      model.showNotice("写作进程中断，已提交的正文仍在文章库。")
      if !recoveredProcess {
        recoveredProcess = true
        load()
      }
    }
  }
}
