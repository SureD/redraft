# Personal Agent 的归属与运行

假设你把助手命名为「青禾」，职责是陪你推敲中文非虚构写作。今天你在第一篇稿里说「以后引文都保留原话」，明天打开另一篇文章，青禾应沿用你确认的约定。第一篇稿的原文、对话和草稿则留在原处。即使运行进程已经退出，你仍能回答三个问题：这是哪个助手，它现在知道什么，它刚才依据什么采取行动。

## 调研得到的设计依据

| 一手资料 | 机制 | Redraft 的取舍 |
| --- | --- | --- |
| [Letta · Stateful agents](https://docs.letta.com/concepts/stateful-agents) | 同一持久身份可以有多个会话，各会话共享助手的长期记忆。 | 助手有独立 ID、名字、职责和作者约定。重命名不改变 ID。 |
| [LangGraph · Persistence](https://docs.langchain.com/oss/python/langgraph/persistence) | 线程内的检查点用于恢复，跨线程的数据由单独的 store 按命名空间管理。 | 作者约定跨稿生效，稿件的对话、证据与候选新稿随各自稿库保存。 |
| [OpenClaw · Agent workspace](https://docs.openclaw.ai/concepts/agent-workspace) | 身份、协作方式与用户资料有可检查的工作区文件，会话状态单独保存。 | 作者可查看和编辑自己的设置，可随时删除某条约定；运行框架只取得本轮所需的投影。 |
| [Anthropic · Context engineering](https://www.anthropic.com/engineering/effective-context-engineering-for-ai-agents) | 提供材料标识，按需要读取，可节省上下文并提高信息相关性。 | 每次从已提交版本装入稿件标识、标题和选段。助手通过工具分页取原文。 |
| [MCP · Architecture](https://modelcontextprotocol.io/docs/learn/architecture) | MCP 规定发现能力及执行工具的协议，宿主仍负责怎样选取上下文和使用结果。 | 客户端注册工具描述和处理器，再按任务类型暴露。模型可以自行选择工具，普通提问可以直接作答。 |
| [DSH · SDK server](https://github.com/deepseek-ai/deepseek-harness/tree/master/packages/sdk/server) | SDK 提供初始化、发送消息、会话恢复和运行事件。工具服务可通过 MCP 接入。 | 首个执行后端通过 SDK 接受会话，通过 MCP 回到本地处理器。 |

这些系统的实现取舍各不相同。下面是针对个人作者、本机稿库和已有编辑器作出的产品设计。

## 所有权

| 组件 | 它决定什么 | 生命周期 |
| --- | --- | --- |
| 个人身份与记忆 | 助手叫什么、承担什么职责、作者明确要求以后沿用什么 | 属于作者，跨文章与稿库，退出应用后可恢复 |
| 会话与工作记录 | 当前在帮哪篇文章，作者问过什么，收到过哪些资料和候选稿 | 按助手身份与具体工作对象隔离 |
| 上下文管理 | 选中哪份材料、哪个修订、哪些段落和哪一段选区。每次行动重新生成快照 | 一次行动 |
| 能力注册与行动权限 | 当前可以读取什么、能提交哪些产物、什么改变需要作者采用 | 客户端注册，按本轮情形开放 |
| 执行后端 | 如何调模型、使用上下文窗口、选择工具、执行多步循环、恢复原生会话 | 可替换。原生会话 ID 只对对应后端有效 |
| 写作客户端 | 编辑、选段、提供已提交的稿件、展示回答及建议、保存经作者采用的成果 | Redraft 窗口和稿库 |

```mermaid
flowchart LR
  U[作者的委托 / 稿件编辑事件] --> H[Personal Agent 宿主]
  P[个人身份与长期约定] --> H
  T[工作线程与历史产物] <--> H
  W[当前稿件版本和选段] --> C[上下文提供器]
  C --> H
  H -->|本轮身份、材料和工具清单| R[DSH 运行时]
  R <-->|模型推理| M[已配置的模型]
  R <-->|发现并调用工具| G[客户端能力注册表]
  G -->|只读或提交候选| A[建议 / 来源 / 草稿 / 记忆提议]
  A --> H
  H -->|作者采用| S[稿库 / 个人长期约定]
```

## 一次委托如何完成

1. 作者选一段话，问「这个开头对第一次来的读者友好吗？」。客户端确认输入法和 WebKit 已提交当前文字，然后冻结文章、版本和选区。
2. 宿主解析作者身份和这篇稿件的会话。它装入职责、已确认的约定与小份上下文。模型可以直接答复，也可以分页读取更多正文、对照原句留下意见，或在需要证据时查资料。
3. 工具在客户端执行。段落建议必须落在本轮实际提供的块和原句上；资料链接来自实际检索结果；新稿先成为可预览的产物。
4. 回答与产物归入发起请求的会话。作者若说「以后都先从读者的角度看」，助手可提议记住，作者采用后才写入长期约定。

## 停笔后生成修订稿

同一位助手按稿件另有一个编辑会话。写作停下后，工作区将已提交的完整稿件交给它。每轮从当前稿件读取原文，并提交内容摘要和少量可核对的原句替换，优先修正明确的语病、错字和重复。客户端将替换应用在同一版本的副本上，保留图表和文档结构。

作者在「更多」菜单打开修订稿，阅读摘要、改动和完整正文，确认后可另存为新文章。编辑会话沿用同一身份和作者的长期约定，与手动委托各自保存。重新编辑时，工作区按新版本准备候选稿。

## 后端替换与部署

Redraft 的可读会话记录是工作连续性的基础。DSH 的原生日志提供在同一后端恢复推理和工具历史的能力。切换后端时，由宿主用同一身份、长期约定和已保存的相关会话摘要启动新的原生会话。不同厂商的内部推理状态没有通用迁移格式。

首版由打开的 Redraft 托管执行。应用关闭后保留身份与记录，后台运行随宿主退出。若以后让助手在 Redraft 关闭时继续接收任务，可以把同一内核放进本机服务，由服务持有任务队列、会话和调度。此时编辑器只发布已提交的稿件版本和选区，服务不能把关闭前的选区当成当前输入。跨设备同步、其他渠道和长任务重试也应有各自的验收条件。

## 扩展自己的助手

- **改协作方式。** 在客户端编辑助手的名称、职责或长期约定。身份 ID 与模型配置分别保存。现有会话下次委托也应使用最新约定。
- **加一种上下文。** 注册一个有名字的投影，例如稿件目标读者，接收本轮状态并返回可编码值。体积较大的材料只给出引用，再提供按需读取的工具。
- **加一种能力。** 注册工具名称、输入 schema 和处理器，例如查询作者的私有术语表。处理器限制本轮可读范围，返回结果。运行时会把工具提供给模型；只有用户需要操作的产物才需要新交互。
- **加一个后端。** 实现通用 `AgentRuntime`，把 `AgentTurn` 映射为该后端的会话调用，把发现及执行工具映射为 `AgentToolbox`。用同一组测试验证多轮、取消、会话隔离、真实工具调用和明确完成状态。

独立内核在 [PersonalAgentKit](../Packages/PersonalAgentKit/Sources/PersonalAgentKit)，写作能力在 [WritingEnvironment.swift](../App/Agent/WritingEnvironment.swift)。内核中的测试用另一个业务域注册上下文和工具，验证扩展不需要依赖 SwiftUI、稿件类型或 DSH。

例如，给自己的助手接入一份编辑用语表。先把「当前有哪些词条」作为小份上下文，再让模型按需查询具体释义。在应用装配 `WorkspaceViewModel` 时传入 `agentExtensions: additions` 即可。

```swift
import PersonalAgentKit

let glossary = ["岸线": "本刊统一用「岸线」指水陆交界。"]
var additions = WritingAgentExtensions()
additions.context.register("glossary_terms") { _ in
  .array(glossary.keys.sorted().map(AgentJSON.string))
}
additions.register(.init(
  name: "lookup_house_term", description: "查询作者的编辑用语表",
  inputSchema: [
    "type": .string("object"),
    "properties": .object(["term": .object(["type": .string("string")])]),
    "required": .array([.string("term")]), "additionalProperties": .bool(false),
  ]
)) { _, args in
  guard case .string(let term) = args["term"] else { throw AgentToolError.invalidArguments }
  return glossary[term] ?? "这份用语表没有收录该词。"
}
```

现在问「这段里的岸线合不合我们平时的用词？」，运行时可以发现并调用 `lookup_house_term`。处理器也可以使用第一个参数取得本轮稿件快照。扩展随作者主动委托注册。编辑会话使用读取稿件和提交修订稿这两项能力。可运行的注册与隔离示例见[写作环境测试](../Tests/WritingEnvironmentTests.swift)。
