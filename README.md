# Redraft

Redraft 是一款原生 macOS Markdown 写作编辑器。打开就能写，作者可以按需请自己的个人助手读稿、查资料或一起推敲想法。

## 运行 Swift 原型

运行 `make run`，首次打开时选择 Documents 下的写作文件夹，也可选其他位置。点工具栏的「＋ 新建文章」或按 `⌘N`，就能在当前文件夹开始写新稿。用 `/` 或段落旁的「＋」选择标题层级、正文、清单、图片和表格。选中文字即可排版。未命名稿件用正文首行显示，动笔后才生成文件。

从侧栏选文件夹，按 `⌘1` 进入列表，按 `⌘2` 打开画廊。按 `⇧⌘F` 搜索整个稿件库的标题和正文，按 `⌃⌘S` 收起或显示文件夹。选择「文件 → 新建文件夹…」可在写作目录中创建子目录，选中后新稿就保存在那里。

正文由随 App 发布的开源 [BlockNote](https://github.com/TypeCellOS/BlockNote) 编辑。写作时点右上角的星形图标打开 Draft 助手，再点一次即可收起。「文件」菜单提供「导出 Markdown 和附件…」和「写完并保存到 Notion」。「工作区」菜单可复制段落摘录，查看字数、批注范围和段落轨迹，或阅读本轮批注。右键文件名可以共享 Markdown 文件。

- Core 的 `Article`、`DocumentBlock`、语义富文本、版本和审阅类型是统一数据契约；`ArticleSession` 持有一篇文章的当前文档、版本快照、本轮批注和历轮成稿，文档修改只能经会话提交。标题、图片、表格、格式和标记均属于同一份文档状态。
- `WorkspaceStore` 持有文章会话集合和改写范例；`WorkspaceViewModel` 观察 Store，计算只读 `ArticleViewState`、筛选结果与统计。`WorkspaceState` 只保存当前窗口的选择、搜索、侧栏与弹窗草稿，不再复制正文。
- `BlockNoteDocument` 在编辑页结构与带 ID 的 Core 文档之间转换。正文、附件和批注决策由文章会话负责；只有明确选择的新稿或外部正文更新才会重建编辑页。
- 生产启动不填充示例稿。演示文章、插画和改稿规则在 `App/Preview` 中供注入与测试。
- 写作窗口跟随系统深浅色，窄窗仍可在左侧找稿。也可以从「工作区 → Draft 助手」打开当前文章的对话。

[开发流程](devflow.md)

## 从菜单栏把灵感写成草稿

点击 macOS 菜单栏的「灵感星」，点左下角的「打开 Redraft」即可回到主窗口。即使窗口已关闭或最小化，也能接着写原稿。面板里没写完的内容会保留。

想把灵感写成草稿时，点面板右下角的「保存」。草稿会立即出现在侧栏的「灵感」文件夹，面板里可以接着记下一条。

点击面板下方的一条记录，面板收起，主编辑器打开同一篇草稿。菜单栏一直显示保存时的原文。灵感超过两条时，点省略号可展开完整记录。

Draft 助手会在后台根据灵感原文拟一个简短标题。模型不可用时，继续使用从原文提取的标题。你自己改过的标题会保留。

关掉主窗口，仍可以从菜单栏保存和打开草稿。新草稿存到所选稿件文件夹的 `灵感/` 子目录。还没选稿件文件夹时，原文先保存在本机，选好后自动同步。退出并重开 Redraft 后，关联照常可用。

## 使用 Draft 助手

平时直接写。停笔后助手会读已提交的稿件，修正明确的语病、错字和重复表达，并给出简短的内容摘要。修订稿准备好后，从「工作区 → 查看修订稿」打开，读完整正文和摘要，决定是否另存为一篇新文章。可以在助手设置里开关「自动生成修订稿」。

打开「Draft 助手」，在「助手设置」里为它命名，并写下职责和长期协作约定。你也可以直接提出要求，例如“第一次来这里的读者能看懂这个开头吗？”。需要时引用选段，在同一篇稿里追问。对话中提出的行文意见可定位原段，资料可打开来源。

同一位助手跨稿件和稿库使用。对话中的记忆提议由作者点「记住」后进入长期约定，之后可以编辑和删除。读稿和对话各有工作会话，沿用这份约定。本机个人配置在 `~/Library/Application Support/Redraft/Personal Agent/profile.json`，各篇对话、最新修订和原生会话记录随当前文件夹的 `.redraft/agent/` 保存。

### 安装助手运行环境

Draft 助手由 DeepSeek Harness（DSH）运行。打开稿件文件夹后，按 `⌘,` 或点「Redraft → 助手设置…」。也可以在 Draft 助手面板右上角打开同一设置。

1. **安装运行环境。** 如果尚未安装，点「安装 DeepSeek Harness」。需要 Node.js 24.9 或更高版本及 npm。安装时可以停止，完成后会自动检查。已经安装可用版本时无需重复安装。安装仅提供运行环境，模型服务和所需凭证由 DSH 配置提供。
2. **选择写作模型。** 默认跟随本机配置。打开设置或点击刷新，会读取已配置的模型。如果已在 DSH 的 SDK 配置中将 `magpie` 指向本机网关，还会查询该网关的模型列表。网关无法连接时仍可查看本机配置和已选模型。
3. **点「保存」。** 灵感拟标题、对话和自动修订从下一次请求起使用这个模型。选择在这台 Mac 的不同稿件文件夹之间共用。可以随时选回「跟随默认设置」。取消会放弃本次偏好修改，已安装的运行环境会保留。

开发时也可运行 `make dsh-install`，与应用内安装使用相同版本。用 `REDRAFT_DSH_PATH` 可指定 CLI。跟随默认设置时，`REDRAFT_DSH_PROVIDER` 和 `REDRAFT_DSH_MODEL` 分别覆盖 SDK 的默认服务商和模型。应用优先使用显式 `DSH_HOME`，其次是存在 `cordis.patch.yml` 的 Redraft 专属目录 `~/Library/Application Support/Redraft/DSH/home/`，最后沿用 DSH 默认位置。 [官方 SDK profile](https://github.com/deepseek-ai/deepseek-harness/tree/master/packages/bundle/sdk-app)

作为开发者，可以在内核中注册其他上下文与工具，或替换执行后端。设计与扩展示例见[个人 Agent 架构](docs/personal-agent.md)。

## 稿件文件夹

- **在 Finder 中显示。** 点击工具栏的文件名，或选择「文件 → 在 Finder 中显示」，即可选中当前稿的 Markdown 文件。右键画廊或列表中的任意文章也能定位，正在写的稿件保持打开。新稿首次保存后才有文件名。
- **读取与写入。** 每篇正文是 UTF-8 Markdown，图片在同一稿件文件夹树里并通过相对路径引用。悬停在文件名上可以查看路径和修改时间，保存失败时点击提示可查看原因并重试。`⌘S` 立即保存。用「文件 → 打开稿件文件夹…」切换目录，或用「文件 → 重新读取稿件文件夹」载入从其他编辑器写入的内容。
- **带走文件和历史。** 复制稿件及图片即可在其他工具中读稿。要保留改稿历史、批注和发送记录，请连同隐藏的 `.redraft` 搬移整个文件夹。单独改名或移动一个 `.md` 时，Redraft 会按新路径读入，历史仍保留在旧路径对应的附加记录中。原先版本的本机稿件会只读迁入选定文件夹，原始数据保留在原处。
- **隔离调试。** 在仓库根目录用 `REDRAFT_DOCUMENTS_PATH` 指定一个已存在的绝对目录。使用此参数时，只在同时显式指定原库路径 `REDRAFT_LIBRARY_PATH` 的情况下尝试迁移旧稿。

```sh
open -n --env 'REDRAFT_DOCUMENTS_PATH=/绝对路径/测试稿件' \
  .build/Build/Products/Debug/Redraft.app
```

## 保存到 Notion

在 Notion 建立内部集成，并在目标页面的「添加连接」里授予访问。然后在 Redraft 的「文件 → Notion 设置…」填入该页面链接和内部集成令牌。令牌存在 macOS 钥匙串。点击「文件 → 写完并保存到 Notion」后，当前稿先写入本机，再送往这个目标页面。成功后可在 Redraft 直接打开生成的页面。Notion 的授权规则见 [内部集成设置](https://developers.notion.com/guides/authorization/overview#internal-connection-auth-flow-set-up)。

待发送的稿件可以在重开应用后继续。连接问题会显示发送状态，反复提交同一版会复用成功记录。如果 Notion 没有确认页面是否成功创建，Redraft 会要求核对，避免重复创建。

## 数据与状态入口

| 文件 | 责任 |
| --- | --- |
| `Packages/RedraftCore/Sources/RedraftCore/Document.swift` | 文章、内容块、图片、表格和版本快照 |
| `Packages/RedraftCore/Sources/RedraftCore/RichText.swift` | 语义段落、文字样式与块内 UTF-16 范围 |
| `Packages/RedraftCore/Sources/RedraftCore/Review.swift` | 改稿请求、基准版本、批注、作者决定和成稿轮次 |
| `Packages/RedraftCore/Sources/RedraftCore/ArticleSession.swift` | 一篇文章的唯一文档修改入口和会话生命周期 |
| `WebEditor/src/editor.tsx` 与 `App/Editor/BlockNoteEditor.swift` | 整篇编辑器、组字与原生提交 |
| `Packages/RedraftCore/Sources/RedraftCore/BlockNoteDocument.swift` | 块树与现有文字、图片、表格及其身份之间的转换 |
| `App/Models/WorkspaceStore.swift` 与 `App/Models/MarkdownFolderLibrary.swift` | 文章会话及改写范例的所有者，加载和保存 Markdown 文件夹 |
| `Packages/PersonalAgentKit/` | 可单独使用的个人身份、上下文注册、能力注册与运行时契约 |
| `App/Agent/` 与 `App/Models/WritingAgentSession.swift` | 写作领域装配、会话及产物、DSH SDK 和 MCP 工具回调 |
| `App/Notion/` | 目标页授权、Notion 归档和本机发送队列 |
| `App/Ideas/` | 菜单栏灵感、本机输入草稿和稿件关联 |
| `App/Models/WorkspaceState.swift` | 窗口交互状态，不存文章正文 |
| `App/Models/ProofreadingSession.swift` 与 `App/Review/ProofreadingProvider.swift` | 后台检查当前段落，过滤已过期的建议，调用本机模型或基础规则 |
| `App/Models/ArticleViewState.swift` | 从会话产生的只读界面投影 |
| `App/Models/WorkspaceContentSource.swift` | 初始文章来源的注入接口 |
| `App/RedraftApp.swift` | 本次运行使用哪些来源和服务的装配入口 |

## 本地开发

需要 macOS 26+、Xcode 26+、XcodeGen、Node.js 22+ 与 npm。将 Xcode 设为当前开发工具。首次 `make run` 按 `WebEditor/package-lock.json` 安装构建依赖，需要网络；构建好的 `.app` 可离线使用。无需启动 Web 服务。

在仓库根目录运行以下命令。

| 命令 | 用途 |
| --- | --- |
| `make web-editor` | 按锁文件打包本地 JS、CSS 与第三方许可证 |
| `make project` | 从 `project.yml` 生成 `Redraft.xcodeproj`，可用 Xcode 打开 |
| `make build` | 生成工程并构建 Debug 版 App |
| `make run` | 构建并打开 Redraft 窗口 |
| `make release` | 构建本机 Release 版到 `.build/release/Redraft.app` |
| `make architecture` | 更新可离线打开的架构页面 |
| `make monitor` | 启动本机需求运行看板，查看 Agent 分工、待决策事项和验收记录 |
| `make test` | 验证 Core 文档不变量、版本与审阅状态、异步取消和过期结果隔离 |
| `make test-ui` | 验证注入数据、共享会话、过期润色建议的隔离、批注阅读与成稿 |
| `make test-editor` | 在真实 WKWebView 中验证首焦点、编辑、组字、润色应用与撤销、图表和 Markdown 导出 |
| `npm --prefix WebEditor test` | 对打包资源运行浏览器交互测试，需要先 `make web-editor`，以及本机安装的 Chrome 或环境变量 `REDRAFT_CHROME` 指定的 Chromium |
| `make test-dsh` | 验证安装和重试、模型选择、Magpie 发现、跨回合恢复和工具调用 |
| `make test-agent` | 验证个人配置、上下文分页与工具产物的权限范围 |
| `make test-library` | 在临时稿件文件夹验证文件保存、关闭重开及旧稿迁移 |
| `make test-ideas` | 用临时文件验证想法草稿、保存、编辑和失败恢复 |
| `make test-notion` | 通过模拟服务验证发送、重试和去重 |
| `make snapshots` | 渲染真实原生视图，输出写作、文章库和批注的深浅色与窄窗截图到 `.build/ui-snapshots` |
| `make lint` | 按随 Xcode 提供的 swift-format 默认规范检查全部 Swift 源码 |

### 构建本机 Release

开发完成后，先退出已打开的 Redraft，再在仓库根目录运行以下命令。也可以运行 `make release`，随后在 Finder 中打开生成的 App。

```sh
./scripts/build-release.sh --open
```

脚本按锁文件构建编辑器，使用 Xcode 的 Release 配置编译，并检查 App 签名和资源。验证成功后更新 `.build/release/Redraft.app`，构建或检查失败时保留上一次产物。这个 App 使用本机签名，适合在开发机上反复体验。Draft 助手使用本机配置的模型服务，首次使用前请完成上面的「安装助手运行环境」。

[产品规划](design.md) · [技术讨论](technical.md) · [架构视图](architecture.html) · [开发流程](devflow.md) · [开发日志](devlog/README.md)

架构视图依次展示模块定义、依赖关系与实现状态，点击模块可查看对应的源码依据。更新时先核对 `scripts/architecture.json` 中的状态与证据，再运行 `make architecture`。完成代码与设计核对后，用 `python3 scripts/update_architecture.py --source-hash` 获取基线，更新 `reviewedSourceHash` 和 `reviewedAt`。生成日期代表快照时间，状态核对日期代表人工审阅时间。

## 需求运行看板

### 在 Codex 中启动一次需求

打开 Redraft 项目，新建聊天。主 Agent 使用这条聊天所选的模型，可以在派单前选好用于规划的模型。输入 `$redraft-flow:start`，从技能列表选中它，然后写下需求和你要看到的结果。例如：

> $redraft-flow:start 实现「重开文章后恢复草稿」。按模块分工。验收时关闭并重新打开应用，检查草稿内容和版本能否恢复。

主 Agent 会登记需求和验收条件、分派受影响的模块，并给出本次需求的看板链接。看板中的「等待决策」会写明需要决定的问题。直接在这条聊天里答复，主 Agent 会把决定交给负责的模块继续实施。任务行显示 Codex 最近收到的启停事件；等待原因和验证结果由负责的 Agent 上报。最后由主 Agent 按最初的场景验收。

**第一次在一台 Mac 上启用。** 在 Redraft 仓库根目录执行以下两条命令。安装到本机 Codex 后，在桌面应用的「设置 → Hooks」中审阅并信任 Redraft Flow 的 `SubagentStart` 和 `SubagentStop`；CLI 可用 `/hooks`。新聊天会加载已启用的插件。钩子只为已登记的需求保存会话、子 Agent 和轮次标识及启停时间。[Codex 插件事件说明](https://learn.chatgpt.com/docs/hooks#plugin-bundled-hooks)

```sh
codex plugin marketplace add ./plugins
codex plugin add redraft-flow@redraft-local
```

### 查看记录或手动接入

在仓库根目录运行 `make monitor`，从架构页右上角进入[需求运行看板](http://127.0.0.1:8765/)。服务仅在本机监听，使用 Python 3.9 或更新版本的标准库。页面每四秒读取一次最新记录。关闭服务后记录仍在 `.build/agent-monitor.sqlite3`，可重新启动继续查看。需要更换端口时运行 `python3 scripts/agent_monitor.py serve --port 8766`，打开命令输出的地址。

主 Agent 在需求开始时登记目标、验收场景和分工。例如，以下命令记录一项文章库任务。

```sh
python3 scripts/agent_monitor.py new draft-recovery --title '重开文章后恢复草稿' --goal '退出后能继续编辑上次的草稿' --acceptance '保存、退出、重开，核对内容与版本；保存中断后仍能打开上一版'
python3 scripts/agent_monitor.py task draft-recovery disk --module library --agent '文章库 Agent' --summary '实现归档的可靠写入并验证中断恢复'
```

| 信号 | 如何记录 |
| --- | --- |
| 桌面聊天内的子 Agent | 插件把启停事件按父会话和子 Agent 标识关联到模块任务。具体进展由子 Agent 用 `report` 上报，也可由主 Agent 指定 `--source coordinator` 转记。未启用事件时仍可使用这两种上报方式。 |
| 从命令行启动的 Agent | 在原启动命令前加 `python3 scripts/agent_monitor.py run draft-recovery disk --`。工具启动该命令，记录进程心跳、退出和失败。命令的正常输出继续留在终端。 |
| 卡点与待决策 | 用 `report` 记录 `waiting` 并填写 `--waiting-for`，或记录 `decision` 并填写 `--decision` 和可选的 `--recommendation`。决定传回 Agent 后，上报新状态即可移出待决策区。 |
| 模块完成与整体验收 | 模块验证后上报 `done`。主 Agent 用 `review` 记录整体验收；标记 `accepted` 时附上集成验证证据。 |

例如，文章库 Agent 已经完成实现、正在等会话侧样例时，可以这样更新。

```sh
python3 scripts/agent_monitor.py report draft-recovery disk waiting --summary '开始验证磁盘恢复' --waiting-for '文章会话提供包含修改历史的快照样例'
```

运行 `python3 scripts/agent_monitor.py report --help` 可查看任务状态和字段。默认数据属于当前工作区。跨多个 Git 工作树使用自动事件时，将需求登记在 Git 主检出目录的 `.build/agent-monitor.sqlite3`，把这个绝对路径作为 `--db` 传给各工作树的命令。插件先在当前工作树查找已登记的会话，再到主检出目录查找。用 `python3 -B -m unittest discover -s scripts/tests -v` 验证看板与任务关联，用 `python3 -B -m unittest discover -s plugins/redraft-flow/tests -v` 验证插件接收事件的行为。
