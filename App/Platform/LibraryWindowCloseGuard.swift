import AppKit
import SwiftUI

struct LibraryWindowCloseGuard: NSViewRepresentable {
  let model: WorkspaceViewModel

  func makeNSView(context: Context) -> CloseGuardView { CloseGuardView(model: model) }
  func updateNSView(_ view: CloseGuardView, context: Context) {}
}

final class CloseGuardView: NSView {
  private let gate: CloseGate

  init(model: WorkspaceViewModel) {
    gate = CloseGate(model: model)
    super.init(frame: .zero)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("Not implemented") }

  override func viewWillMove(toWindow newWindow: NSWindow?) {
    if let window, window.delegate === gate { window.delegate = gate.original }
    super.viewWillMove(toWindow: newWindow)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window, window.delegate !== gate {
      gate.original = window.delegate
      window.delegate = gate
    }
  }
}

@MainActor
private final class CloseGate: NSObject, NSWindowDelegate {
  // AppKit consults these Objective-C forwarding methods on the window's main thread.
  nonisolated(unsafe) weak var original: (any NSWindowDelegate)?
  private let model: WorkspaceViewModel
  private var saving = false
  private var closeApproved = false

  init(model: WorkspaceViewModel) { self.model = model }

  nonisolated override func responds(to selector: Selector!) -> Bool {
    if super.responds(to: selector) { return true }
    return original?.responds(to: selector) == true
  }

  nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
    original
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if closeApproved { return original?.windowShouldClose?(sender) ?? true }
    guard !saving else { return false }
    if model.isExportingLibrary {
      model.showNotice("请等 SQLite 导出结束后再关闭窗口。")
      return false
    }
    saving = true
    Task { [weak sender] in
      defer { saving = false }
      do {
        try await model.checkpointAndSave()
        closeApproved = true
        defer { closeApproved = false }
        sender?.performClose(nil)
      } catch {
        model.showNotice("窗口仍然打开。保存未完成：\(error.localizedDescription)")
      }
    }
    return false
  }
}
