import AppKit
import RedraftCore
import SwiftUI
import WebKit

/// Renders only the test application's own disposable window (never the desktop).
@main
struct NativeUISnapshots {
  @MainActor static func main() throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    let output = URL(
      fileURLWithPath: CommandLine.arguments.dropFirst().first ?? ".build/ui-snapshots")
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let model = try WorkspaceViewModel(
      store: WorkspaceStore(seed: DemoWorkspaceContentSource().load()),
      reviewProvider: DemoReviewProvider(), agentRuntime: SnapshotAssistant(),
      agentDelay: .seconds(3600))
    let balcony = model.articles.first { $0.title == "阳台的一年" }!
    let host = NSHostingView(
      rootView: WorkspaceView(model: model, linkedIdeaDraftIDs: [balcony.id]).environment(
        \.documentImageResolver, DemoImageResolver()))
    host.sizingOptions = []
    host.autoresizingMask = [.width, .height]
    let window = OffscreenTestWindow(
      contentRect: NSRect(x: -8000, y: -8000, width: 1220, height: 820),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.animationBehavior = .none
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }

    func capture(
      _ name: String, width: CGFloat = 1220, height: CGFloat = 820, dark: Bool = false,
      editorWidth: CGFloat? = nil
    ) throws {
      app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.appearance = app.appearance
      let size = NSSize(width: width, height: height)
      window.setContentSize(size)
      host.setFrameSize(size)
      host.layoutSubtreeIfNeeded()
      var webImage: NSImage?
      var webFrame: NSRect?
      if model.state.section == .articles, model.state.presentation != .gallery,
        let article = model.currentArticle
      {
        try window.waitForEditor(editable: !model.isEditorLocked)
        let firstID = article.blocks[0].id.uuidString.lowercased()
        try window.waitFor("Wrong document rendered for \(name)") {
          try window.js("!!document.querySelector('[data-id=\"\(firstID)\" i]')") as? Bool == true
        }
        if let editorWidth {
          try window.waitFor("Wrong writing width in \(name)") {
            abs((window.web?.bounds.width ?? 0) - editorWidth) < 1
          }
        }
        try window.waitFor("Wrong editor appearance in \(name)") {
          try window.js("matchMedia('(prefers-color-scheme: dark)').matches") as? Bool == dark
        }
        if let web = window.web {
          let frame = web.convert(web.bounds, to: host)
          webFrame =
            host.isFlipped
            ? NSRect(
              x: frame.minX, y: size.height - frame.maxY, width: frame.width, height: frame.height)
            : frame
          var returned = false
          web.takeSnapshot(with: nil) { image, _ in
            webImage = image
            returned = true
          }
          try window.waitFor("WebKit snapshot timed out") { returned }
          guard webImage != nil else {
            throw PaperTestFailure(message: "Empty WebKit capture: \(name)")
          }
        }
      }
      guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
        throw PaperTestFailure(message: name)
      }
      host.cacheDisplay(in: host.bounds, to: rep)
      let image = NSImage(size: size, flipped: false) { frame in
        rep.draw(in: frame)
        if let webImage, let webFrame {
          // WebKit is composited separately. Keep the overlaid native title visible.
          NSGraphicsContext.saveGraphicsState()
          NSBezierPath(
            rect: NSRect(
              x: webFrame.minX, y: webFrame.minY, width: webFrame.width,
              height: webFrame.height - WorkspaceLayout.headerHeight)
          ).addClip()
          webImage.draw(in: webFrame)
          NSGraphicsContext.restoreGraphicsState()
        }
        return true
      }
      guard let tiff = image.tiffRepresentation,
        let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
      else { throw PaperTestFailure(message: name) }
      try png.write(to: output.appendingPathComponent(name + ".png"))
      print("Rendered \(name): \(Int(width)) × \(Int(height))")
    }

    model.newArticle()
    try capture("new-article-light", editorWidth: 992)
    let page = window.web
    model.openArticle(balcony.id)
    try window.waitFor("The document list did not open the selected article") {
      model.currentArticle?.id == balcony.id
    }
    try capture("writing-light", editorWidth: 992)
    try window.waitFor("Tables must start on the same line as body paragraphs") {
      try window.js(
        """
        const editor = document.querySelector('.bn-editor');
        Math.abs(editor.querySelector('table').getBoundingClientRect().left -
          editor.querySelector('p').getBoundingClientRect().left) < 0.5;
        """
      ) as? Bool == true
    }
    try capture("writing-compact-light", width: 780, height: 560, editorWidth: 552)
    try capture("writing-compact-dark", width: 780, height: 560, dark: true, editorWidth: 552)
    model.state.sidebarVisible = false
    try capture("writing-compact-focused", width: 780, height: 560, editorWidth: 780)
    guard window.web === page else {
      throw PaperTestFailure(message: "Resizing and hiding the list must preserve the WKWebView")
    }
    model.state.sidebarVisible = true
    let diary = model.articles.first { $0.title == "写日记的第一百天" }!
    model.selectArticle(diary.id)
    try capture("diary-dark", dark: true, editorWidth: 992)
    let pending = model.articles.first { $0.phase == .ready }!
    model.selectArticle(pending.id)
    // Offscreen windows may not receive a display tick for inspector transitions.
    var transaction = Transaction(animation: nil)
    transaction.disablesAnimations = true
    withTransaction(transaction) { model.enterReview() }
    try capture("annotations-light", editorWidth: 900)
    try capture("annotations-compact", width: 780, height: 560, editorWidth: 460)
    try capture("annotations-dark", dark: true, editorWidth: 900)
    precondition(model.currentArticle?.blocks == pending.blocks)
    withTransaction(transaction) { model.state.inspectorVisible = false }
    try capture("review-closed-light", editorWidth: 992)
    model.showExamples()
    try capture("examples-light")
    model.createArticle()
    try capture("new-article-compact", width: 780, height: 560, editorWidth: 552)
    model.showGallery()
    try window.waitFor("Missing gallery") { model.state.presentation == .gallery }
    try capture("gallery", width: 1000, height: 660)
    model.showList()
    try capture("list", width: 1000, height: 660, editorWidth: 521)
    withTransaction(transaction) { model.toggleAssistant() }
    try capture("assistant", width: 1000, height: 660, editorWidth: 680)
    try capture("assistant-compact-dark", width: 780, height: 560, dark: true, editorWidth: 460)
    guard model.sendToAgent("这句话怎么写得更生动？", selection: "在朝南的小阳台上摆了三个花盆。")
    else { throw PaperTestFailure(message: "Cannot start the sample conversation") }
    try window.waitFor("The sample reply did not reach the assistant") {
      model.agent.exchanges.last?.state == .completed
    }
    try capture("assistant-reply", width: 1000, height: 660, editorWidth: 680)
    try capture("assistant-reply-dark", width: 780, height: 560, dark: true, editorWidth: 460)
    withTransaction(transaction) { model.toggleAssistant() }
    model.showGallery()
    try window.waitFor("Missing search gallery") { model.state.presentation == .gallery }
    model.state.articleQuery = "没有匹配的文档示例"
    try capture("document-search-empty", width: 780, height: 560)
    model.browseFolder(WorkspaceStore.ideaFolderName)
    try window.waitFor("The Ideas folder must show only the linked draft") {
      model.state.folder == WorkspaceStore.ideaFolderName
        && model.filteredArticles.map(\.id) == [balcony.id]
    }
    try capture("ideas-light", width: 780, height: 560)
    try capture("ideas-dark", width: 780, height: 560, dark: true)
  }
}

private struct SnapshotAssistant: AgentRuntime {
  let identifier = "snapshot"

  func run(_ turn: AgentTurn, tools: AgentToolbox) async throws -> String {
    "可以让读者看见阳台有多小。\n\n朝南的阳台只够摆下三个花盆，第四个得挤到窗台上。"
  }
}
