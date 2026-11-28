import AppKit
import UniformTypeIdentifiers

@MainActor
final class SQLiteExportPanel: NSObject, NSOpenSavePanelDelegate {
  static func destination(for window: NSWindow, currentOnly: Bool, previous: URL?) async -> URL? {
    let delegate = SQLiteExportPanel()
    let panel = NSSavePanel()
    panel.delegate = delegate
    panel.title = currentOnly ? "导出当前稿为 SQLite" : "导出整库为 SQLite"
    panel.prompt = "导出"
    panel.message = "选择存放独立 SQLite 副本的文件夹。可选 iCloud 云盘或外置磁盘。"
    panel.canCreateDirectories = true
    panel.isExtensionHidden = false
    panel.allowedContentTypes = [UTType(filenameExtension: "sqlite3") ?? .data]
    panel.directoryURL = previous?.deletingLastPathComponent()
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd_HH-mm-ss"
    let timestamp = format.string(from: Date())
    panel.nameFieldStringValue = "Redraft-\(currentOnly ? "稿件" : "文章库")-\(timestamp).sqlite3"
    let response = await panel.beginSheetModal(for: window)
    return withExtendedLifetime(delegate) { response == .OK ? panel.url : nil }
  }

  func panel(_ sender: Any, validate url: URL) throws {
    try SQLiteLibrary.validateExportDestination(url)
  }
}
