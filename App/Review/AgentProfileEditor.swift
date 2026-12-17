import SwiftUI

struct AgentProfileEditor: View {
  @ObservedObject var model: WorkspaceViewModel
  @State var profile: PersonalAgentProfile
  @State var automaticRevisionEnabled: Bool
  @State private var saveError: String?
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("助手设置").font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
      field("助手名字") {
        TextField("名字", text: $profile.name)
          .accessibilityLabel("助手名字")
      }
      field("职责") {
        TextField("希望助手怎样与你合作", text: $profile.instructions, axis: .vertical)
          .lineLimit(3...6).accessibilityLabel("助手职责")
      }
      field("长期约定") {
        TextField("在不同稿件中沿用的偏好", text: $profile.authorNotes, axis: .vertical)
          .lineLimit(3...8).accessibilityLabel("长期约定")
      }
      Toggle("自动生成修订稿", isOn: $automaticRevisionEnabled)
        .toggleStyle(.switch).controlSize(.small)
        .help("停笔后准备修订稿，可在“工作区”菜单中查看")
      if let saveError {
        Text(verbatim: saveError).font(.callout).foregroundStyle(PaperTheme.deletion)
      }
      HStack {
        Spacer()
        Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("保存") {
          if profile == model.agent.profile || model.saveAgentProfile(profile) {
            model.setAgentBackgroundEnabled(automaticRevisionEnabled)
            dismiss()
          } else {
            saveError = model.agent.historyError ?? "未能保存助手设置。"
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .textFieldStyle(.roundedBorder)
    .padding(24).frame(width: 400)
    .background(PaperTheme.paper)
  }

  private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content)
    -> some View
  {
    VStack(alignment: .leading, spacing: 6) {
      Text(label).font(.callout.weight(.medium))
      content()
    }
  }
}
