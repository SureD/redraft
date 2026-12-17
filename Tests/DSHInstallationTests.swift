import Foundation

enum DSHInstallationTests {
  private struct Failure: Error { let message: String }

  static func run() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("Redraft install \(UUID())")
    let bin = root.appendingPathComponent("bin")
    let directory = root.appendingPathComponent("Application Support/Redraft/DSH")
    let record = directory.appendingPathComponent("npm-arguments")
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }

    func expect(_ check: Bool, _ message: String) throws {
      guard check else { throw Failure(message: message) }
    }
    func script(_ name: String, _ body: String) throws {
      let url = bin.appendingPathComponent(name)
      try ("#!/bin/sh\n" + body + "\n").write(to: url, atomically: true, encoding: .utf8)
      try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }
    var env = ["PATH": bin.path, "DEEPSEEK_API_KEY": "sensitive-value"]
    func installation(timeout: Duration = .seconds(5)) -> DSHInstallation {
      DSHInstallation(
        environment: env, directory: directory, fallbackPaths: [], installTimeout: timeout)
    }
    func expectFailure(_ installer: DSHInstallation, containing message: String) async throws {
      do {
        try await installer.install()
        throw Failure(message: "Installation unexpectedly succeeded")
      } catch let error as LocalizedError {
        try expect(
          error.localizedDescription.contains(message)
            && !error.localizedDescription.contains("sensitive-value"),
          "An installation failure must be actionable and redact subprocess output")
      }
    }

    try expect(await installation().status() == .needsNode, "Missing Node.js")
    try script("node", "exit 1")
    try expect(await installation().status() == .needsNode, "Unsupported Node.js")
    try script("node", #"[ "$1" = "-e" ]"#)
    try expect(await installation().status() == .needsNPM, "Missing package manager")
    try script("npm", #"echo sensitive-value >&2; exit 1"#)
    env["REDRAFT_DSH_PATH"] = "relative/dsh"
    try expect(await installation().status() == .invalidPath, "Invalid explicit path")
    try await expectFailure(installation(), containing: "重新检查")
    env["REDRAFT_DSH_PATH"] = nil
    try expect(await installation().status() == .available, "Installation available on demand")
    try expect(!fm.fileExists(atPath: directory.path), "Inspection must not create an installation")
    try await expectFailure(installation(), containing: "检查网络")
    try script(
      "npm",
      #"""
      /bin/mkdir -p "$3/node_modules/.bin"
      printf '%s\n' '#!/bin/sh' 'exit 1' > "$3/node_modules/.bin/dsh"
      /bin/chmod 700 "$3/node_modules/.bin/dsh"
      """#)
    try await expectFailure(installation(), containing: "无法启动")
    try script("npm", "exec /bin/sleep 10")
    try await expectFailure(installation(timeout: .milliseconds(100)), containing: "超时")

    let home = directory.appendingPathComponent("home")
    let patch = home.appendingPathComponent("cordis.patch.yml")
    try fm.createDirectory(at: home, withIntermediateDirectories: true)
    try Data("keep".utf8).write(to: patch)
    try script(
      "npm",
      #"""
      [ -z "$DEEPSEEK_API_KEY" ] || exit 1
      printf '%s\n' "$@" >> "$3/npm-arguments"
      /bin/mkdir -p "$3/node_modules/.bin"
      printf '%s\n' '#!/bin/sh' '[ "$1" = "--version" ]' > "$3/node_modules/.bin/dsh"
      /bin/chmod 700 "$3/node_modules/.bin/dsh"
      """#)
    let installer = installation()
    try expect(await installer.status() == .available, "Retry without restarting the app")
    try expect(!fm.fileExists(atPath: record.path), "Status must not start npm install")
    try await installer.install()
    try expect(await installer.status() == .installed, "Verify the new launcher")
    try await installer.install()
    let arguments = try String(contentsOf: record, encoding: .utf8).split(separator: "\n")
    try expect(
      arguments.map(String.init) == [
        "install", "--prefix", directory.path, "--no-audit", "--no-fund", "--omit=dev",
        "--save-exact", "@deepseek-ai/dsh@0.2.2-rc.5",
      ], "Exactly one install with a pinned package and a single dedicated path argument")
    let resolved = try installer.resolve()
    try expect(
      resolved.node.path == bin.appendingPathComponent("node").path
        && resolved.executable.path
          == directory.appendingPathComponent("node_modules/.bin/dsh").path
        && resolved.environment["DSH_HOME"] == home.path,
      "Use the same managed installation and home at runtime")
    try expect(try Data(contentsOf: patch) == Data("keep".utf8), "Preserve existing configuration")

    try script("custom", "exit 1")
    env["REDRAFT_DSH_PATH"] = bin.appendingPathComponent("custom").path
    env["DSH_HOME"] = root.path
    try expect(await installation().status() == .unavailable, "Failed explicit launcher probe")
    try await expectFailure(installation(), containing: "重新检查")
    try script("custom", "exit 0")
    let explicit = try installation().resolve()
    try expect(
      explicit.executable.path == env["REDRAFT_DSH_PATH"]
        && explicit.environment["DSH_HOME"] == root.path,
      "Respect both explicit overrides")

    try script("custom", "echo sensitive-value >&2; /bin/dd if=/dev/zero bs=65536 count=8")
    let output = try await installer.output(
      explicit.executable, [], environment: env, timeout: .seconds(5))
    try expect(output == Data(count: 524_288), "Drain large responses without including stderr")
    try script("custom", "exec /bin/sleep 10")
    let waiting = Task {
      try await installer.output(
        explicit.executable, [], environment: explicit.environment, timeout: .seconds(5))
    }
    try await Task.sleep(for: .milliseconds(100))
    waiting.cancel()
    do {
      _ = try await waiting.value
      throw Failure(message: "Cancellation must not return partial output")
    } catch is CancellationError {}
  }
}
