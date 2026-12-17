import SwiftUI

struct WritingAgentPanel: View {
  @ObservedObject var model: WorkspaceViewModel
  @State private var request = ""
  @State private var attachment: String?
  @State private var followsReply = true
  @FocusState private var composing: Bool

  var body: some View {
    VStack(spacing: 0) {
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 24) {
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
            VStack(spacing: 8) {
              DraftAssistantMark().frame(width: 44, height: 44)
                .padding(.bottom, 6)
              Text("想先聊聊什么？")
                .font(.system(size: 17, weight: .semibold))
              Text("可以让我读整篇稿，\n也可以选中文字，只聊这一段。")
                .font(.body).multilineTextAlignment(.center).lineSpacing(4)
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
      composer
    }
  }

  private func exchangeView(_ exchange: WritingExchange) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      VStack(alignment: .leading, spacing: 6) {
        if let selection = exchange.selection {
          quotation(selection).textSelection(.enabled)
        }
        passage(exchange.request)
      }
      .padding(.horizontal, 12).padding(.vertical, 9)
      .background(PaperTheme.inspiration.opacity(0.16), in: RoundedRectangle(cornerRadius: 14))
      .frame(maxWidth: .infinity, alignment: .trailing)
      .padding(.leading, 24).padding(.bottom, 8)
      .accessibilityElement(children: .contain)
      .accessibilityLabel("你")
      HStack(spacing: 6) {
        DraftAssistantMark.buttonIcon
        Text(verbatim: model.agent.profile?.name ?? "Draft 助手")
          .font(.body.weight(.semibold))
      }
      if let reply = exchange.reply, !reply.isEmpty { passage(reply) }
      ForEach(Array(exchange.artifacts.enumerated()), id: \.offset) { _, item in artifact(item) }
      exchangeStatus(exchange)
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
        .font(.callout.weight(.medium)).foregroundStyle(PaperTheme.ink)
        .padding(.leading, 8)
        .overlay(alignment: .leading) { Rectangle().fill(PaperTheme.inspiration).frame(width: 2) }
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

  private func quotation(_ text: String) -> some View {
    Text(verbatim: text)
      .font(.callout).foregroundStyle(PaperTheme.secondaryText)
      .lineLimit(3).padding(.leading, 8)
      .overlay(alignment: .leading) { Rectangle().fill(PaperTheme.inspiration).frame(width: 2) }
  }

  private var canSend: Bool {
    !model.agent.isResponding && model.agent.profile != nil && model.agent.historyError == nil
      && !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  private func send() {
    let prompt = request.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canSend, model.sendToAgent(prompt, selection: attachment) else { return }
    request = ""
    attachment = nil
  }

  private var composer: some View {
    let shape = RoundedRectangle(cornerRadius: 16)
    return VStack(alignment: .leading, spacing: 8) {
      if let attachment {
        HStack(spacing: 6) {
          quotation(attachment)
          Spacer()
          Button("移除引文", systemImage: "xmark.circle") {
            self.attachment = nil
          }
          .labelStyle(.iconOnly).buttonStyle(.plain).help("移除引文")
        }
      }
      TextField("请我读稿、改写或查资料", text: $request, axis: .vertical)
        .textFieldStyle(.plain).font(.body).lineLimit(2...5)
        .focused($composing)
        .accessibilityLabel("给 Draft 助手的消息")
        .padding(.horizontal, 2)
      HStack {
        if let selection = model.agentSelectedText, selection != attachment {
          Button("引用选中文字", systemImage: "quote.opening") {
            attachment = selection
            composing = true
          }
          .buttonStyle(.plain).font(.callout.weight(.medium))
        }
        Spacer()
        Button(action: send) {
          Image(systemName: "arrow.up")
            .font(.system(size: 15, weight: .bold))
            .foregroundStyle(canSend ? Color.black : PaperTheme.ink.opacity(0.55))
            .frame(width: 28, height: 28)
            .background(PaperTheme.inspiration.opacity(canSend ? 1 : 0.2), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("发送").help("发送")
        .disabled(!canSend)
      }
    }
    .padding(.leading, 12).padding(.trailing, 9).padding(.top, 12).padding(.bottom, 9)
    .background {
      shape.fill(PaperTheme.paper).onTapGesture { composing = true }
    }
    .overlay {
      shape.strokeBorder(
        composing ? PaperTheme.inspiration : PaperTheme.separator, lineWidth: composing ? 1.5 : 1
      ).allowsHitTesting(false)
    }
    .padding([.horizontal, .bottom], 14).padding(.top, 6)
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
