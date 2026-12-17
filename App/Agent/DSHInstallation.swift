import Darwin
import Foundation

struct DSHInstallation: Sendable {
  enum Status: Sendable, Equatable {
    case installed, available, needsNode, needsNPM, invalidPath, unavailable
  }

  private let environment: [String: String]
  private let directory: URL
  private let paths: [String]
  private let installTimeout: Duration

  init(
    environment: [String: String] = ProcessInfo.processInfo.environment, directory: URL? = nil,
    fallbackPaths: [String]? = nil, installTimeout: Duration = .seconds(300)
  ) {
    let home = FileManager.default.homeDirectoryForCurrentUser
    self.environment = environment
    self.directory =
      directory ?? home.appendingPathComponent("Library/Application Support/Redraft/DSH")
    self.installTimeout = installTimeout
    let fallback =
      fallbackPaths ?? [
        "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
        home.appendingPathComponent(".local/bin").path,
      ]
    paths =
      (environment["PATH"] ?? "").split(separator: ":").filter { $0.hasPrefix("/") }
      .map(String.init) + fallback
  }

  private var managed: URL { directory.appendingPathComponent("node_modules/.bin/dsh") }

  private func executable(_ path: String) -> URL? {
    let fm = FileManager.default
    var isDirectory: ObjCBool = false
    guard path.hasPrefix("/"), fm.fileExists(atPath: path, isDirectory: &isDirectory),
      !isDirectory.boolValue, fm.isExecutableFile(atPath: path)
    else { return nil }
    return URL(fileURLWithPath: path)
  }

  private func find(_ name: String, in paths: [String]) -> URL? {
    paths.lazy.compactMap { executable($0 + "/" + name) }.first
  }

  private var dsh: URL? {
    if let path = environment["REDRAFT_DSH_PATH"] { return executable(path) }
    return executable(managed.path) ?? find("dsh", in: paths)
  }

  private func searchPaths(for dsh: URL?) -> [String] {
    guard let dsh else { return paths }
    return [dsh.deletingLastPathComponent().path] + paths
  }

  func resolve() throws -> (node: URL, executable: URL, environment: [String: String]) {
    guard let dsh else { throw DSHRuntimeError.missing }
    let bins = searchPaths(for: dsh)
    guard let node = find("node", in: bins) else { throw DSHRuntimeError.missing }
    var env = environment
    env["PATH"] = bins.joined(separator: ":")
    env["DSH_TELEMETRY_DISABLED"] = "1"
    env["DSH_PRIMARY_RUNTIME"] = ""
    let home = directory.appendingPathComponent("home")
    if env["DSH_HOME"] == nil,
      FileManager.default.fileExists(atPath: home.appendingPathComponent("cordis.patch.yml").path)
    {
      env["DSH_HOME"] = home.path
    }
    return (node, dsh, env)
  }

  func status() async -> Status {
    let candidate = dsh
    if environment["REDRAFT_DSH_PATH"] != nil, candidate == nil { return .invalidPath }
    let bins = searchPaths(for: candidate)
    guard let node = find("node", in: bins) else { return .needsNode }
    let check = """
      const [major, minor] = process.versions.node.split('.').map(Number);
      process.exit(major > 24 || (major === 24 && minor >= 9) ? 0 : 1);
      """
    guard (try? await run(node, ["-e", check], environment: environment)) != nil else {
      return .needsNode
    }
    if let candidate, let resolved = try? resolve() {
      if (try? await run(candidate, ["--version"], environment: resolved.environment)) != nil {
        return .installed
      }
      // A failed npm install can leave a broken local launcher. Only repair our own copy.
      if environment["REDRAFT_DSH_PATH"] != nil || candidate != managed { return .unavailable }
    }
    return find("npm", in: paths) == nil ? .needsNPM : .available
  }

  func install() async throws {
    let state = await status()
    try Task.checkCancellation()
    if state == .installed { return }
    guard state == .available, let npm = find("npm", in: paths) else {
      throw InstallationError.requirements
    }
    do {
      try FileManager.default.createDirectory(
        at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    } catch { throw InstallationError.directory }
    // Package install scripts don't need access to model credentials.
    let keys = [
      "HOME", "USER", "LOGNAME", "TMPDIR", "LANG", "LC_ALL", "LC_CTYPE",
      "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "NODE_EXTRA_CA_CERTS", "SSL_CERT_FILE",
    ]
    var env = environment.filter { keys.contains($0.key.uppercased()) }
    env["PATH"] = paths.joined(separator: ":")
    try await run(
      npm,
      [
        "install", "--prefix", directory.path, "--no-audit", "--no-fund", "--omit=dev",
        "--save-exact", "@deepseek-ai/dsh@0.2.2-rc.5",
      ],
      environment: env, cwd: directory, timeout: installTimeout)
    let result = await status()
    try Task.checkCancellation()
    guard result == .installed, dsh == managed else { throw InstallationError.verification }
  }

  func output(
    _ executable: URL, _ arguments: [String], environment: [String: String], timeout: Duration
  ) async throws -> Data {
    try await run(executable, arguments, environment: environment, timeout: timeout, capture: true)
  }

  @discardableResult
  private func run(
    _ executable: URL, _ arguments: [String], environment: [String: String],
    cwd: URL? = nil, timeout: Duration = .seconds(5), capture: Bool = false
  ) async throws -> Data {
    try Task.checkCancellation()
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.currentDirectoryURL = cwd ?? FileManager.default.temporaryDirectory
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    let pipe = capture ? Pipe() : nil
    if let pipe {
      // Drain the pipe as the child runs without blocking cancellation on a silent process.
      let fd = pipe.fileHandleForReading.fileDescriptor
      guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw InstallationError.failed }
      process.standardOutput = pipe
    } else {
      process.standardOutput = FileHandle.nullDevice
    }
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { throw InstallationError.failed }
    let deadline = ContinuousClock.now.advanced(by: timeout)
    defer {
      if process.isRunning {
        process.terminate()
        if process.isRunning { kill(process.processIdentifier, SIGKILL) }
      }
    }
    var data = Data()
    var bytes = [UInt8](repeating: 0, count: capture ? 32 * 1024 : 0)
    while true {
      try Task.checkCancellation()
      guard ContinuousClock.now < deadline else { throw InstallationError.timeout }
      let running = process.isRunning
      if let pipe {
        let count = read(pipe.fileHandleForReading.fileDescriptor, &bytes, bytes.count)
        if count > 0 {
          guard data.count + count <= 4 * 1024 * 1024 else { throw InstallationError.failed }
          data.append(bytes, count: count)
          continue
        }
        if count < 0 && errno == EINTR { continue }
        if count < 0 && errno != EAGAIN { throw InstallationError.failed }
      }
      if !running { break }
      try await Task.sleep(for: .milliseconds(capture ? 10 : 50))
    }
    guard process.terminationStatus == 0 else { throw InstallationError.failed }
    return data
  }

  private enum InstallationError: LocalizedError {
    case requirements, directory, failed, timeout, verification

    var errorDescription: String? {
      switch self {
      case .requirements: "安装条件已变化。请重新检查运行环境。"
      case .directory: "无法创建安装目录。请检查本机存储空间和写入权限。"
      case .failed: "未能安装运行组件。请检查网络连接和写入权限后重试。"
      case .timeout: "下载或安装超时。请检查网络连接后重试。"
      case .verification: "安装后无法启动运行组件。请重试安装。"
      }
    }
  }
}
