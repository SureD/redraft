import SwiftUI

struct AgentProfileEditor: View {
  @ObservedObject var model: WorkspaceViewModel
  @State var profile: PersonalAgentProfile
  @State var automaticRevisionEnabled: Bool
  @State var selectedModel: DSHModelRoute?
  @State private var installing = false
  @State private var saveError: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let runtime = model.agent.runtime as? DSHAgentRuntime {
        AssistantModelSettings(
          runtime: runtime, selection: $selectedModel, installing: $installing)
        Divider()
      }
      Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 14) {
        GridRow {
          label("助手名字")
          TextField("名字", text: $profile.name)
            .accessibilityLabel("助手名字")
        }
        GridRow {
          label("职责")
          TextField("希望助手怎样与你合作", text: $profile.instructions, axis: .vertical)
            .lineLimit(3...5).accessibilityLabel("助手职责")
        }
        GridRow {
          label("长期约定")
          TextField("在不同稿件中沿用的偏好", text: $profile.authorNotes, axis: .vertical)
            .lineLimit(3...5).accessibilityLabel("长期约定")
        }
      }
      Toggle("自动生成修订稿", isOn: $automaticRevisionEnabled)
        .toggleStyle(.switch).controlSize(.small)
        .help("停笔后准备修订稿，可在“工作区”菜单中查看")
      if let saveError {
        Text(verbatim: saveError).font(.callout).foregroundStyle(PaperTheme.deletion)
      }
      HStack {
        Spacer()
        Button("取消", action: model.dismissSheet).keyboardShortcut(.cancelAction)
        Button("保存", action: save)
          .keyboardShortcut(.defaultAction)
          .disabled(profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      .disabled(installing)
    }
    .textFieldStyle(.roundedBorder)
    .interactiveDismissDisabled(installing)
  }

  private func label(_ title: String) -> some View {
    Text(title).font(.callout.weight(.medium)).padding(.top, 4)
  }

  private func save() {
    guard profile == model.agent.profile || model.saveAgentProfile(profile) else {
      saveError = model.agent.historyError ?? "未能保存助手设置。"
      return
    }
    model.setAgentBackgroundEnabled(automaticRevisionEnabled)
    model.agent.selectModel(selectedModel)
    model.dismissSheet()
  }
}
