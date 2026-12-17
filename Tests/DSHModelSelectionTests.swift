import Foundation
import RedraftCore

enum DSHModelSelectionTests {
  private struct Failure: Error { let message: String }

  // Echo the model visible to each subprocess, including the separate revision and title turns.
  private static let bridge = #"""
    import { createInterface } from 'node:readline';
    const provider = process.env.REDRAFT_DSH_PROVIDER, model = process.env.REDRAFT_DSH_MODEL;
    const send = frame => console.log(JSON.stringify(frame));
    function final(text) {
      send({type:'final', text});
      read.close();
      process.stdin.destroy();
    }
    const read = createInterface({input:process.stdin});
    read.on('line', line => {
      const msg = JSON.parse(line);
      if (msg.type === 'start') {
        if (msg.tools.some(tool => tool.name === 'propose_revision')) {
          send({type:'tool', name:'read_manuscript', arguments:{cursor:0}, id:1});
        } else if (!msg.tools.length) {
          final(model);
        } else {
          const mode = msg.resume ? 'resumed' : msg.prompt.includes('旧对话') ? 'recovered' : 'new';
          final(provider + ' ' + model + ' ' + mode);
        }
      } else if (msg.id === 1) {
        send({type:'tool', name:'propose_revision', arguments:{summary:model, corrections:[]}, id:2});
      } else {
        final('done');
      }
    });
    """#

  @MainActor
  static func run(in folder: URL, environment: [String: String]) async throws {
    let suite = "dev.redraft.tests.models.\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let url = folder.appendingPathComponent("test-route.mjs")
    try bridge.write(to: url, atomically: true, encoding: .utf8)
    let base = DSHAgentRuntime(environment: environment, timeout: .seconds(6), bridgeURL: url)
    let article = Article(title: "河岸", blocks: [.init(text: .init(string: "路旁开了花。"))])
    let identity = PersonalAgentProfileStore(directory: folder.appendingPathComponent("identity"))
    func open() -> WritingAgentSession {
      let session = WritingAgentSession(
        runtime: base, delay: .milliseconds(50), preferences: preferences,
        library: folder, profileStore: identity)
      session.update(article)
      return session
    }
    func expect(_ value: Bool, _ message: String) throws {
      if !value { throw Failure(message: message) }
    }
    func wait(_ message: String, for predicate: () -> Bool) async throws {
      let deadline = ContinuousClock.now.advanced(by: .seconds(8))
      while !predicate(), ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }
      try expect(predicate(), message)
    }
    func ask(_ session: WritingAgentSession, expecting reply: String) async throws {
      try expect(session.send("读一读", selection: nil, checkpoint: {}), "Dispatch the question")
      try await wait("Receive an answer for \(reply)") { !session.isResponding }
      try expect(session.exchanges.last?.reply == reply, "Expected \(reply)")
    }

    let agent = open()
    try await ask(agent, expecting: "deepseek-official deepseek-flash new")
    try await wait("Initial revision") { agent.manuscriptRevision?.summary == "deepseek-flash" }
    let choice = DSHModelRoute(provider: "magpie", model: "codex/sample")
    agent.selectModel(choice)
    try expect(agent.manuscriptRevision == nil, "Drop the cached preview on model change")
    try await wait("Re-read the unchanged article with the selected model") {
      agent.manuscriptRevision?.summary == choice.model
    }
    try await ask(agent, expecting: "magpie codex/sample recovered")
    try expect(
      try await agent.suggestIdeaTitle(from: "有一天") == choice.model,
      "Use the same model for independent title suggestions")
    agent.stop()

    let again = open()
    defer { again.stop() }
    try expect(DSHModelRoute.load(from: preferences) == choice, "Persist the exact model pair")
    try await ask(again, expecting: "magpie codex/sample resumed")
    again.selectModel(nil)
    try expect(DSHModelRoute.load(from: preferences) == nil, "Forget an explicit choice")
    try await ask(again, expecting: "deepseek-official deepseek-flash recovered")
    try expect(again.exchanges.count == 4, "Switching models preserves the readable journal")
  }
}
