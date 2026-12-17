import SwiftUI

struct AssistantModelSettings: View {
  let runtime: DSHAgentRuntime
  @Binding var selection: DSHModelRoute?
  @Binding var installing: Bool

  @State private var status: DSHInstallation.Status?
  @State private var catalog: DSHModelCatalog?
  @State private var problem: String?
  @State private var checking = true
  @State private var refresh = 0
  @State private var installationTask: Task<Void, Never>?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text("写作模型").font(.callout.weight(.medium))
        Spacer()
        if checking || installing {
          ProgressView().controlSize(.small)
          Text(installing ? "正在安装…" : "正在检查…")
            .font(.callout).foregroundStyle(.secondary)
          if installing {
            Button("停止安装") { installationTask?.cancel() }
          }
        } else {
          if status == .installed {
            Label("已安装 DeepSeek Harness", systemImage: "checkmark.circle")
              .font(.callout).foregroundStyle(.secondary)
          }
          Button {
            refresh += 1
          } label: {
            Label("刷新模型和安装状态", systemImage: "arrow.clockwise")
              .labelStyle(.iconOnly)
          }
          .buttonStyle(.borderless)
          .help("刷新模型和安装状态")
        }
      }
      if status == nil || status == .installed || selection != nil {
        modelPicker
      }
      if !checking && !installing {
        installationHelp
        if let warning {
          Text(verbatim: warning)
            .font(.callout).foregroundStyle(PaperTheme.deletion)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
    .task(id: refresh) { await check() }
  }

  private var modelPicker: some View {
    VStack(alignment: .leading, spacing: 6) {
      Picker("写作模型", selection: $selection) {
        Text(verbatim: catalog?.defaultRoute.map { "跟随默认设置 · " + $0.title } ?? "跟随默认设置")
          .tag(DSHModelRoute?.none)
        if let selection, catalog?.routes.contains(selection) != true {
          Text(verbatim: selection.title).tag(Optional(selection))
        }
        ForEach(catalog?.routes ?? [], id: \.self) { route in
          Text(verbatim: route.title).tag(Optional(route))
        }
      }
      .labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
      .disabled(checking || installing || (selection == nil && catalog?.routes.isEmpty != false))
      Text("用于灵感标题、对话和自动修订。保存后从下一次请求开始使用。")
        .font(.callout).foregroundStyle(PaperTheme.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private var installationHelp: some View {
    switch status {
    case .available:
      HStack {
        Text("下载并安装到这台 Mac，供 Draft 助手使用。")
          .font(.callout).foregroundStyle(.secondary)
        Spacer()
        Button("安装 DeepSeek Harness", action: install)
      }
    case .needsNode, .needsNPM:
      Text(status == .needsNode ? "请先安装 Node.js 24.9 或更高版本，再点刷新。" : "请安装含 npm 的 Node.js，再点刷新。")
        .font(.callout)
      Link("下载 Node.js", destination: URL(string: "https://nodejs.org/zh-cn/download")!)
    case .invalidPath:
      Text("指定的助手运行程序不可用。请检查启动路径后重试。").font(.callout)
    case .unavailable:
      Text("未能启动已安装的运行环境。请检查安装后点刷新。").font(.callout)
    default:
      EmptyView()
    }
  }

  private var warning: String? {
    if let problem { return problem }
    guard let catalog else { return nil }
    if catalog.gateway == .failed {
      return "无法从本机 Magpie 获取模型。已保留本机配置和当前选择，请检查网关后刷新。"
    }
    if catalog.routes.isEmpty { return "还没有可选模型。请先为 DeepSeek Harness 配置模型服务，再点刷新。" }
    if let selection, !catalog.routes.contains(selection) {
      return "列表中未找到所选模型。请检查模型服务，或选择其他模型。"
    }
    return nil
  }

  private func check() async {
    checking = true
    problem = nil
    defer { checking = false }
    let result = await runtime.installation.status()
    guard !Task.isCancelled else { return }
    status = result
    catalog = nil
    guard result == .installed else { return }
    do {
      catalog = try await runtime.modelCatalog(refreshGateway: true)
    } catch {
      problem = "无法读取模型列表。请检查 DeepSeek Harness 的模型配置后刷新。"
    }
  }

  private func install() {
    guard !installing, !checking, status == .available else { return }
    installing = true
    installationTask = Task {
      defer {
        installing = false
        installationTask = nil
      }
      do {
        try await runtime.installation.install()
        refresh += 1
      } catch is CancellationError {
        refresh += 1
      } catch {
        problem = error.localizedDescription
      }
    }
  }
}

extension DSHModelRoute {
  fileprivate var title: String {
    let name = provider == "magpie" ? "Magpie" : provider
    return name + " · " + model
  }
}
