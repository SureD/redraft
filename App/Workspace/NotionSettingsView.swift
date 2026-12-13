import AppKit
import SwiftUI

struct NotionSettingsView: View {
  @ObservedObject var model: WorkspaceViewModel
  @State private var parent = ""
  @State private var token = ""
  @State private var error: String?
  @State private var connecting = false

  var body: some View {
    if let queue = model.publishingQueue {
      Text("为 Notion 中的目标页面添加内部集成，然后填写页面链接和集成令牌。设置好后，从「文件」菜单选择「写完并保存到 Notion」即可发送稿件。")
        .font(.callout).foregroundStyle(PaperTheme.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
      Link(
        "打开 Notion 集成管理",
        destination: URL(string: "https://app.notion.com/developers/connections")!
      )
      .font(.callout)
      VStack(alignment: .leading, spacing: 12) {
        TextField("Notion 页面链接或 ID", text: $parent)
        SecureField(queue.destination == nil ? "内部集成令牌" : "新令牌（保留原令牌可留空）", text: $token)
      }
      .textFieldStyle(.roundedBorder)
      .disabled(connecting)
      if let error {
        Text(error).font(.callout).foregroundStyle(PaperTheme.deletion).textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
      }
      if let message = queue.queueNotice {
        Text(message).font(.callout).foregroundStyle(PaperTheme.deletion).textSelection(.enabled)
      }
      publicationStatus(queue)
      HStack {
        if let destination = queue.destination {
          Link("打开目标页面", destination: destination.pageURL).font(.callout)
        }
        Spacer()
        Button("关闭", action: model.dismissSheet)
        Button(connecting ? "正在连接…" : "连接") { connect(queue) }
          .buttonStyle(.borderedProminent)
          .disabled(connecting || parent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      .onAppear { parent = queue.destination?.pageURL.absoluteString ?? "" }
    } else {
      Text(model.notionUnavailable ?? "无法打开此稿件文件夹的发送队列。")
        .font(.callout).foregroundStyle(PaperTheme.deletion).textSelection(.enabled)
      HStack {
        Spacer()
        Button("关闭", action: model.dismissSheet).keyboardShortcut(.defaultAction)
      }
    }
  }

  @ViewBuilder private func publicationStatus(_ queue: NotionPublishingQueue) -> some View {
    switch model.notionStatus {
    case .waiting(let reason):
      Text(reason).font(.callout).foregroundStyle(PaperTheme.secondaryText)
      Button("立即重试发送", action: queue.retryPending)
    case .needsAttention(let reason):
      Text(reason).font(.callout).foregroundStyle(PaperTheme.deletion).textSelection(.enabled)
      if let url = model.notionInspectionURL {
        Link("前往 Notion 核对", destination: url).font(.callout)
      }
    default:
      EmptyView()
    }
  }

  private func connect(_ queue: NotionPublishingQueue) {
    connecting = true
    error = nil
    Task {
      defer { connecting = false }
      do {
        try await queue.configure(parent: parent, token: token.isEmpty ? nil : token)
        token = ""
        model.dismissSheet()
        model.showNotice("Notion 已连接。打开稿件，选择「文件 → 写完并保存到 Notion」即可发送。")
      } catch {
        self.error = error.localizedDescription
      }
    }
  }
}
