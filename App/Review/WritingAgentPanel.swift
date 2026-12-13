import SwiftUI

struct WritingAgentPanel: View {
  @ObservedObject var model: WorkspaceViewModel
  @State private var request = ""
  @State private var attachment: String?
  @State private var followsReply = true

  var body: some View {
    VStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 16) {
            if let error = model.agent.historyError {
              failure(error, retry: model.retryAgentHistory)
            }
            ForEach(model.agent.exchanges) { exchange in
              exchangeView(exchange).id(exchange.id)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(16)
        }
        .overlay {
          if model.agent.exchanges.isEmpty && model.agent.historyError == nil {
            VStack(spacing: 12) {
              DraftAssistantMark().frame(width: 42, height: 42)
              Text("我可以帮你读稿、改句子，\n也可以一起想个标题。")
                .font(.callout).foregroundStyle(PaperTheme.secondaryText)
                .multilineTextAlignment(.center).lineSpacing(3)
            }
            .allowsHitTesting(false)
          }
        }
        .onAppear {
          if let last = model.agent.exchanges.last {
            proxy.scrollTo(last.id, anchor: .top)
          }
        }
        .onChange(of: model.agent.exchanges.last?.id) { _, id in
          followsReply = true
          if let id { proxy.scrollTo(id, anchor: .top) }
        }
        .onScrollPhaseChange { _, phase, context in
          if phase == .idle {
            let geometry = context.geometry
            followsReply = geometry.visibleRect.maxY >= geometry.contentSize.height - 32
          }
        }
        .onChange(of: model.agent.exchanges.last?.state) { _, state in
          if followsReply, state != .running, let last = model.agent.exchanges.last {
            proxy.scrollTo(last.id, anchor: .top)
          }
        }

      }
      WorkspaceLayout.toolbarDivider
      composer
    }
  }

  private func exchangeView(_ exchange: WritingExchange) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("你").font(.caption.weight(.semibold)).foregroundStyle(PaperTheme.secondaryText)
      if let selection = exchange.selection {
        Text(verbatim: selection).font(.caption).foregroundStyle(PaperTheme.secondaryText)
          .lineLimit(3).textSelection(.enabled)
          .padding(.leading, 8)
          .overlay(alignment: .leading) { Rectangle().fill(PaperTheme.separator).frame(width: 2) }
      }
      passage(exchange.request)
      HStack(spacing: 5) {
        DraftAssistantMark().frame(width: 14, height: 14)
        Text(verbatim: model.agent.profile?.name ?? "Draft 助手")
          .font(.caption.weight(.semibold)).foregroundStyle(PaperTheme.ink)
      }
      if let reply = exchange.reply, !reply.isEmpty { passage(reply) }
      ForEach(Array(exchange.artifacts.enumerated()), id: \.offset) { _, item in artifact(item) }
      exchangeStatus(exchange)
      Divider().padding(.top, 4)
    }
  }

  @ViewBuilder private func exchangeStatus(_ exchange: WritingExchange) -> some View {
    switch exchange.state {
    case .running:
      HStack {
        ProgressView().controlSize(.small).accessibilityLabel("等待回复")
        Spacer()
        Button("取消", action: model.cancelAgentAction)
      }
    case .failed(let message):
      exchangeFailure(message, id: exchange.id)
    case .interrupted:
      exchangeFailure("本次委托已中断。", id: exchange.id)
    case .completed:
      EmptyView()
    }
  }

  @ViewBuilder private func exchangeFailure(_ message: String, id: UUID) -> some View {
    if id == model.agent.exchanges.last?.id {
      failure(message, retry: model.retryAgentAction)
    } else {
      failure(message, retry: nil)
    }
  }

  @ViewBuilder private func artifact(_ item: WritingArtifact) -> some View {
    switch item {
    case .source(let source):
      Link(destination: source.url) {
        Label(source.title, systemImage: "arrow.up.right.square").font(.callout)
      }
      .help(source.url.absoluteString)
    case .note(let finding):
      note(finding)
    case .draft(let draft):
      VStack(alignment: .leading, spacing: 8) {
        DisclosureGroup {
          passage(draft.markdown).padding(.top, 6)
        } label: {
          Label(draft.title, systemImage: "doc.text")
            .font(.callout.weight(.medium)).accessibilityLabel("预览新稿，\(draft.title)")
        }
        Button(model.savedAgentDraftID(draft) == nil ? "保存为新文章" : "打开新文章") {
          model.createAgentDraft(draft)
        }
      }.padding(.vertical, 4)
    case .memory(let note):
      let saved =
        model.agent.profile?.authorNotes.components(separatedBy: .newlines).contains(note) == true
      VStack(alignment: .leading, spacing: 6) {
        Text("长期约定").font(.caption).foregroundStyle(PaperTheme.secondaryText)
        passage(note)
        Button(saved ? "已记住" : "记住") { model.rememberAgentNote(note) }
          .disabled(saved)
      }
    }
  }

  private func note(_ finding: AgentFinding) -> some View {
    let canLocate =
      model.currentArticle?.blocks.contains {
        $0.id == finding.blockID && $0.plainText.range(of: finding.quote, options: .literal) != nil
      } == true
    return VStack(alignment: .leading, spacing: 6) {
      Button {
        model.selectAgentFinding(finding)
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
          Text(verbatim: finding.quote).lineLimit(3)
            .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: "scope").font(.caption)
        }
        .font(.callout.weight(.medium)).foregroundStyle(PaperTheme.accent)
        .padding(.leading, 8)
        .overlay(alignment: .leading) { Rectangle().fill(PaperTheme.accent).frame(width: 2) }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain).disabled(!canLocate)
      .help(canLocate ? "定位到原文段落" : "原文已更新")
      .accessibilityLabel("定位原文，\(finding.quote)")
      if !canLocate {
        Text("原文已更新").font(.caption).foregroundStyle(PaperTheme.secondaryText)
      }
      passage(finding.message)
    }
  }

  private var composer: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let attachment {
        HStack(spacing: 6) {
          Image(systemName: "quote.opening")
          Text(verbatim: attachment).lineLimit(2)
          Spacer()
          Button {
            self.attachment = nil
          } label: {
            Image(systemName: "xmark.circle")
          }
          .buttonStyle(.plain).accessibilityLabel("移除引文")
        }
        .font(.caption).foregroundStyle(PaperTheme.secondaryText)
      }
      TextField("请助手读稿、改写或查资料", text: $request, axis: .vertical)
        .textFieldStyle(.roundedBorder).lineLimit(2...5)
        .accessibilityLabel("给 Draft 助手的消息")
      HStack {
        if let selection = model.agentSelectedText, selection != attachment {
          Button("引用选中文字") { attachment = selection }
            .buttonStyle(.link)
        }
        Spacer()
        Button("发送") {
          let prompt = request.trimmingCharacters(in: .whitespacesAndNewlines)
          guard model.sendToAgent(prompt, selection: attachment) else { return }
          request = ""
          attachment = nil
        }
        .disabled(
          model.agent.isResponding || model.agent.profile == nil
            || model.agent.historyError != nil
            || request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(12)
  }

  private func failure(_ message: String, retry: (() -> Void)?) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: message).font(.callout).foregroundStyle(PaperTheme.secondaryText)
        .textSelection(.enabled)
      if let retry { Button("重试", action: retry) }
    }
  }

  private func passage(_ text: String) -> some View {
    Text(verbatim: text).font(.body).lineSpacing(4).textSelection(.enabled)
      .fixedSize(horizontal: false, vertical: true)
  }
}
