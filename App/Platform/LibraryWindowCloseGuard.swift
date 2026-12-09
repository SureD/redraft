import AppKit
import SwiftUI

struct LibraryWindowCloseGuard: NSViewRepresentable {
  let register: (NSWindow) -> Void
  let checkpoint: () async -> Bool

  func makeNSView(context: Context) -> CloseGuardView {
    CloseGuardView(register: register, checkpoint: checkpoint)
  }
  func updateNSView(_ view: CloseGuardView, context: Context) {}
}

final class CloseGuardView: NSView {
  private let gate: CloseGate
  private let register: (NSWindow) -> Void

  init(register: @escaping (NSWindow) -> Void, checkpoint: @escaping () async -> Bool) {
    self.register = register
    gate = CloseGate(checkpoint: checkpoint)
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
      register(window)
    }
  }
}

@MainActor
private final class CloseGate: NSObject, NSWindowDelegate {
  // AppKit consults these Objective-C forwarding methods on the window's main thread.
  nonisolated(unsafe) weak var original: (any NSWindowDelegate)?
  private let checkpoint: () async -> Bool
  private var saving = false

  init(checkpoint: @escaping () async -> Bool) { self.checkpoint = checkpoint }

  nonisolated override func responds(to selector: Selector!) -> Bool {
    if super.responds(to: selector) { return true }
    return original?.responds(to: selector) == true
  }

  nonisolated override func forwardingTarget(for selector: Selector!) -> Any? {
    original
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    guard !saving else { return false }
    saving = true
    Task { [weak sender] in
      defer { saving = false }
      // The menu-bar entry can bring this same SwiftUI scene forward after a close.
      if await checkpoint() { sender?.orderOut(nil) }
    }
    return false
  }
}
