import AppKit
import SwiftUI

enum PaperTheme {
  static let paper = Color(nsColor: .textBackgroundColor)
  static let reviewSurface = Color(nsColor: .windowBackgroundColor)
  static let secondaryPaper = Color(nsColor: .controlBackgroundColor)
  static let fill = Color.primary.opacity(0.065)
  static let separator = Color(nsColor: .separatorColor)
  static let selection = accent.opacity(0.22)
  static let ink = Color(nsColor: textColor)
  static let secondaryText = Color(nsColor: .secondaryLabelColor)
  static let accent = Color.accentColor
  static let inspiration = Color(nsColor: NSColor(named: "AccentColor") ?? .systemYellow)
  static let insertion = Color(nsColor: .systemGreen)
  static let deletion = Color(nsColor: .systemRed)
  static let textColor = NSColor(name: "redraft.body") { appearance in
    let level: CGFloat =
      switch appearance.name {
      case .accessibilityHighContrastAqua, .accessibilityHighContrastVibrantLight: 0
      case .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark: 1
      default: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.863 : 0.271
      }
    return NSColor(srgbRed: level, green: level, blue: level, alpha: 1)
  }
}

enum WorkspaceLayout {
  static let toolbarHeight: CGFloat = 52
  static let toolbarInset: CGFloat = 12
  static let sidebarWidth: CGFloat = 228
  static let titleTop: CGFloat = 20
  static let titleHeight: CGFloat = 32
  static let headerHeight = titleTop + titleHeight + 12

  // The editor uses the same column in paper.css, including the narrow block controls.
  static func textInset(for width: CGFloat) -> CGFloat {
    width < 520 ? 24 : max(48, (width - 720) / 2)
  }

  static var toolbarDivider: some View { Divider() }
}
