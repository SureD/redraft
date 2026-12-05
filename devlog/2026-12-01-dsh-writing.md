# DSH 作为写作运行时

右侧助手接入 DeepSeek Harness 0.2.2-rc.5。作者在左侧写稿，停笔约两秒后，右栏显示有原文可定位的行文建议。关闭面板可以继续后台校对，关闭开关则暂停。查典故支持手输和选词。新稿生成后先呈现预览，保存时另建 Markdown 文档。

## 三个模块的边界

- 编辑器继续拥有光标、组字与撤销。点击建议通过现有块 ID 定位。手动任务执行前先确认 WebKit 输入已经提交。
- 工作区观察文章会话的版本，取消被替代的检查，复用未改动段的结果。前台查询和写稿各次使用发起时的稿件，切换文章会丢弃旧请求。保存新文章走现有稿库。
- 运行时调用官方 `dsh --profile headless`，每个请求使用独立临时目录，通过 stdin 传递资料，并校验最终 JSONL 事件和退出码。写作覆盖配置关闭编码工具。校对按最多 6,000 字或 32 段一批发送，生成可参考当前稿前 12,000 字。典故来源为实际检索到的中文维基百科条目，引用通过页面 ID 关联。 [官方 headless 说明](https://github.com/deepseek-ai/deepseek-harness/tree/master/packages/bundle/headless)

停笔触发与精确定位参考 CodeMirror 的诊断插件。编辑器与分析器分离、旧版本结果失效的处理参考 LSP。两项机制均用 Redraft 原有的文章和块身份实现。 [CodeMirror lint](https://codemirror.net/docs/ref/#lint.linter) · [LSP diagnostics](https://microsoft.github.io/language-server-protocol/specifications/lsp/3.17/specification/#textDocument_publishDiagnostics)

## 实际验收

1. 在真实 BlockNote 窗口内输入“我我昨天去去公园散步”。DSH 经本机 Magpie 返回正确原句并指出重复字。随后查询“卧薪尝胆”，返回中文维基百科条目，同时指出四字连用的最早出处仍待核。 [本次检索条目](https://zh.wikipedia.org/?curid=506361)
2. 要求写一则雨天散步的短文，得到《雨中小路》。确认保存后，重开测试文件夹，原稿与新文章分别存在。生产 App 在独立试写目录启动后，也从默认 DSH 配置得到后台校对建议。
3. 原生面板操作验证覆盖两次定位同一段、暂停和恢复、查询来源、预览与保存，分别检查 1,220 点宽的浅色及 780 点宽的深色窗口。
4. 通过核心包 32 个测试、窗口状态 17 个场景、DSH 进程及协议测试、WebKit 编辑器交互、前端 10 个测试、Markdown 文件夹 8 个场景和 Notion 7 个场景。Swift 格式检查及 Debug App 构建通过。

典故查询以条目摘要为依据，原始文献中的措辞和最早见证可能仍需核对。助手预览及校对意见限于当前窗口，确认保存的新文章可独立重开。
