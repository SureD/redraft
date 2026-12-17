import AppKit
import SwiftUI

@MainActor
final class IdeaStatusItem: NSObject {
  private let statusItem: NSStatusItem
  private let popover = NSPopover()

  init(
    store: IdeaStore, saveIdea: @escaping () -> Void, retrySync: @escaping () -> Void,
    openMainWindow: @escaping () -> Void, openDraft: @escaping (IdeaEntry.ID) -> Void
  ) {
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    super.init()
    popover.behavior = .transient
    popover.animates = false
    let host = NSHostingController(
      rootView: IdeaMenuBarView(
        store: store, saveIdea: saveIdea,
        retrySync: { [weak self, weak store] in
          if store?.issue == nil, store?.syncIssue == .chooseFolder { self?.popover.close() }
          retrySync()
        },
        openMainWindow: { [weak self] in
          self?.popover.close()
          openMainWindow()
        },
        openDraft: { [weak self] id in
          self?.popover.close()
          openDraft(id)
        }))
    host.sizingOptions = [.preferredContentSize]
    popover.contentViewController = host

    let label = "Redraft 灵感"
    let renderer = ImageRenderer(content: DraftAssistantMark.buttonIcon)
    renderer.scale = 2
    let image = renderer.nsImage
    image?.isTemplate = true
    image?.accessibilityDescription = label
    statusItem.button?.image = image
    statusItem.button?.toolTip = label
    statusItem.button?.setAccessibilityLabel(label)
    statusItem.button?.target = self
    statusItem.button?.action = #selector(togglePopover(_:))
  }

  @objc private func togglePopover(_ sender: NSStatusBarButton) {
    if popover.isShown {
      popover.close()
    } else {
      popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
      popover.contentViewController?.view.window?.makeKey()
    }
  }
}
