import Darwin
import Foundation

struct DSHAgentRuntime: AgentRuntime {
  var environment = ProcessInfo.processInfo.environment
  var timeout: Duration = .seconds(180)
  var bridgeURL: URL?

  var route: DSHModelRoute?

  var identifier: String {
    guard let route else { return "dsh-sdk" }
    return "dsh-sdk/\(route.provider.utf8.count):\(route.provider)/\(route.model)"
  }

  var installation: DSHInstallation { DSHInstallation(environment: environment) }

  func bridge() throws -> URL {
    let bridge =
      bridgeURL ?? Bundle.main.url(forResource: "DSHBridge", withExtension: "mjs")
      ?? Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent(
        "DSHBridge.mjs")
    guard let bridge, FileManager.default.fileExists(atPath: bridge.path) else {
      throw DSHRuntimeError.configuration
    }
    return bridge
  }

  func run(_ turn: AgentTurn, tools: AgentToolbox) async throws -> String {
    try Task.checkCancellation()
    let fm = FileManager.default
    let resolved = try installation.resolve()
    var env = resolved.environment
    if let route {
      env["REDRAFT_DSH_PROVIDER"] = route.provider
      env["REDRAFT_DSH_MODEL"] = route.model
    }
    for directory in [turn.storage, turn.workspace] {
      try fm.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    let process = Process()
    process.executableURL = resolved.node
    process.arguments = [try bridge().path, resolved.executable.path]
    process.currentDirectoryURL = turn.workspace
    process.environment = env
    let input = Pipe()
    let output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    let writer = input.fileHandleForWriting
    _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
    let (exits, completion) = AsyncStream<Void>.makeStream()
    process.terminationHandler = { _ in completion.finish() }
    try process.run()
    defer {
      try? writer.close()
      if process.isRunning { process.terminate() }
    }
    let start = TurnRequest(
      sessionID: turn.sessionID, resume: turn.resume, instructions: turn.instructions,
      prompt: turn.prompt, storage: turn.storage.path, workspace: turn.workspace.path,
      tools: tools.descriptors)
    return try await withThrowingTaskGroup(of: String.self) { group in
      group.addTask {
        try await withTaskCancellationHandler {
          try Task.checkCancellation()
          try Self.send(start, to: writer)
          let text = try await Self.readReply(
            from: output.fileHandleForReading, to: writer, tools: tools)
          // Keep shutdown inside the turn deadline without blocking a cooperative thread.
          try writer.close()
          for await _ in exits {}
          try Task.checkCancellation()
          guard process.terminationStatus == 0 else { throw DSHRuntimeError.failed }
          return text
        } onCancel: {
          if process.isRunning { process.terminate() }
        }
      }
      group.addTask {
        try await Task.sleep(for: timeout)
        throw DSHRuntimeError.timeout
      }
      defer { group.cancelAll() }
      guard let first = try await group.next() else { throw DSHRuntimeError.failed }
      try Task.checkCancellation()
      return first
    }
  }

  private struct TurnRequest: Encodable {
    let type = "start"
    let sessionID: String
    let resume: Bool
    let instructions: String
    let prompt: String
    let storage: String
    let workspace: String
    let tools: [AgentToolDescriptor]
  }

  private struct Frame: Decodable {
    let type: String
    let id: Int?
    let name: String?
    let arguments: [String: AgentJSON]?
    let text: String?
    let code: String?
  }

  private struct ToolReply: Encodable {
    let type = "toolResult"
    let id: Int
    let isError: Bool
    let text: String
  }

  private static func send(_ value: some Encodable, to handle: FileHandle) throws {
    var data = try JSONEncoder().encode(value)
    data.append(10)
    try handle.write(contentsOf: data)
  }

  private static func readReply(from reader: FileHandle, to writer: FileHandle, tools: AgentToolbox)
    async throws -> String
  {
    for try await line in reader.bytes.lines {
      try Task.checkCancellation()
      guard line.utf8.count <= 4 * 1024 * 1024 else { throw DSHRuntimeError.failed }
      let frame = try JSONDecoder().decode(Frame.self, from: Data(line.utf8))
      switch frame.type {
      case "tool":
        guard let id = frame.id, let name = frame.name, let args = frame.arguments else {
          throw DSHRuntimeError.failed
        }
        let reply: ToolReply
        do {
          reply = ToolReply(
            id: id, isError: false, text: try await tools.call(name, arguments: args))
        } catch {
          try Task.checkCancellation()
          reply = ToolReply(id: id, isError: true, text: error.localizedDescription)
        }
        try Task.checkCancellation()
        try send(reply, to: writer)
      case "final":
        guard let text = frame.text else { throw DSHRuntimeError.failed }
        return text
      case "error":
        switch frame.code {
        case "sessionMissing": throw AgentRuntimeError.sessionMissing
        case "configuration": throw DSHRuntimeError.configuration
        case "credentials": throw DSHRuntimeError.credentials
        default: throw DSHRuntimeError.failed
        }
      default: throw DSHRuntimeError.failed
      }
    }
    try Task.checkCancellation()
    throw DSHRuntimeError.failed
  }
}

enum DSHRuntimeError: LocalizedError {
  case missing, configuration, credentials, failed, timeout

  static func updatedMessage(_ storedMessage: String) -> String {
    switch storedMessage {
    case "找不到写作运行环境。请检查 DSH 和 Node.js（24.9 或以上）的安装。",
      "Draft 助手缺少运行组件。请按项目 README 的「安装助手运行环境」完成安装后重试。":
      Self.missing.localizedDescription
    case "写作工具或模型线路尚未就绪，请检查运行时的 SDK 配置。":
      Self.configuration.localizedDescription
    default:
      storedMessage
    }
  }

  var errorDescription: String? {
    switch self {
    case .missing: "请打开「助手设置」，安装 Draft 助手的运行环境后重试。"
    case .configuration: "写作工具或模型服务尚未就绪。请在「助手设置」中检查运行环境和所选模型。"
    case .credentials: "模型鉴权失败，请检查所选线路的访问凭证。"
    case .failed: "Draft 助手未完成这次任务，请检查模型服务和网络后重试。"
    case .timeout: "Draft 助手响应超时，请重试。"
    }
  }
}
