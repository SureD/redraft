# Draft 助手与本机 Release 打包

工具栏和对话侧栏显示「Draft 助手」。写作输入框提示可以读稿、改写和查资料。「助手设置」可修改对话名称和长期约定。缺少运行组件时，提示指向 README 的安装步骤。重开带有旧错误提示的对话时，也会显示更新后的文案。

运行 `make release` 将本机 Release 构建写入 `.build/release/Redraft.app`。`./scripts/build-release.sh --open` 可以在生成后打开。脚本在检查资源与签名后才更新产物。构建、资源或签名验证失败时，上一份 App 可继续使用。已将两个旧 Debug App、一个旧预览包和五个空的 App 目录移入废纸篓。

重复构建后，用 `--open` 重新打开成品，核对工具栏、侧栏、设置、缺少组件提示和临时 Markdown 的保存与恢复。用模拟模型服务验证助手运行协议，通过 Swift 包、工作区、真实 WebKit 编辑器和本地稿库测试。
