import Foundation

@main
struct DSHRuntimeTests {
  private struct Failure: Error { let message: String }

  // A deterministic Messages endpoint exercises the installed SDK, MCP discovery and durable
  // replay without a model subscription. Evidence comes from Swift after a real tools/call.
  private static let fixtureModel = #"""
    const http = require('node:http'), fs = require('node:fs');
    const [portFile, observed] = process.argv.slice(1);
    const server = http.createServer(async (req, res) => {
      const parts = [];
      for await (const part of req) parts.push(part);
      const payload = JSON.parse(Buffer.concat(parts).toString());
      const tools = (payload.tools || []).map(tool => tool.name);
      const history = JSON.stringify(payload.messages);
      const evidence = history.includes('checked-by-workspace');
      const resumed = history.includes('resume-this-turn');
      const persona = JSON.stringify(payload.system).includes('writer-owned-identity');
      const ideaTitle = history.includes('河岸标题探针');
      fs.appendFileSync(observed, JSON.stringify({tools, persona, evidence, resumed, ideaTitle}) + '\n');
      const call = !evidence && !resumed && tools.length;
      const block = call ? {type:'tool_use',id:'call_one',name:tools[0],input:{}} : {type:'text',text:''};
      const delta = call ? {type:'input_json_delta',partial_json:'{}'}
        : {type:'text_delta',text:ideaTitle ? '清晨的河岸' : evidence ? 'checked-by-workspace' : 'no evidence'};
      const events = [
        {type:'message_start',message:{id:'test',role:'assistant',type:'message',model:payload.model,
          content:[],usage:{input_tokens:40,output_tokens:1}}},
        {type:'content_block_start',index:0,content_block:block}, {type:'content_block_delta',index:0,delta},
        {type:'content_block_stop',index:0},
        {type:'message_delta',delta:{stop_reason:call ? 'tool_use' : 'end_turn'},usage:{output_tokens:10}},
        {type:'message_stop'}
      ];
      res.writeHead(200, {'content-type':'text/event-stream'});
      for (const e of events) res.write('event: '+e.type+'\ndata: '+JSON.stringify(e)+'\n\n');
      res.end();
    });
    server.listen(0,'127.0.0.1',() => fs.writeFileSync(portFile,String(server.address().port)));
    """#

  private actor Calls {
    var count = 0
    func record() { count += 1 }
  }

  static func main() async throws {
    try await DSHInstallationTests.run()
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("redraft-runtime-test-\(UUID())")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: folder) }
    let session = "session-\(UUID())"
    func turn(_ prompt: String, resume: Bool = false, sessionID: String? = nil) -> AgentTurn {
      AgentTurn(
        sessionID: sessionID ?? session, resume: resume, instructions: "writer-owned-identity",
        prompt: prompt, storage: folder.appendingPathComponent("durable"),
        workspace: folder.appendingPathComponent("work"))
    }
    func expect(_ check: Bool, _ message: String) throws {
      if !check { throw Failure(message: message) }
    }
    var env = ProcessInfo.processInfo.environment
    var runtime = DSHAgentRuntime(environment: ["REDRAFT_DSH_PATH": "/nonexistent/dsh"])
    do {
      _ = try await runtime.run(turn("probe"), tools: .init())
      throw Failure(message: "Missing DSH must be distinguishable")
    } catch DSHRuntimeError.missing {}

    let port = folder.appendingPathComponent("port")
    let observed = folder.appendingPathComponent("observed")
    let model = Process()
    model.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    model.arguments = ["node", "-e", fixtureModel, port.path, observed.path]
    try model.run()
    defer {
      model.terminate()
      model.waitUntilExit()
    }
    let until = ContinuousClock.now.advanced(by: .seconds(8))
    while !fm.fileExists(atPath: port.path), ContinuousClock.now < until {
      try await Task.sleep(for: .milliseconds(20))
    }
    env["DEEPSEEK_BASE_URL"] = "http://127.0.0.1:" + (try String(contentsOf: port, encoding: .utf8))
    env["DEEPSEEK_API_KEY"] = "redraft-local-fixture"
    let home = folder.appendingPathComponent("backend-config")
    try fm.createDirectory(at: home, withIntermediateDirectories: false)
    // A personal SDK profile can add tools with its own row IDs. The turn still exposes exactly its registry.
    try """
    - insert:
        - id: unrelated-user-plugin
          name: '@deepseek-ai/dsh-tool-todo'
    """.write(
      to: home.appendingPathComponent("cordis.patch.yml"), atomically: true, encoding: .utf8)
    env["DSH_HOME"] = home.path
    env["REDRAFT_DSH_PROVIDER"] = "deepseek-official"
    env["REDRAFT_DSH_MODEL"] = "deepseek-flash"
    runtime = DSHAgentRuntime(environment: env, timeout: .seconds(25))

    let catalog = try await runtime.modelCatalog(refreshGateway: false)
    try expect(
      catalog.defaultRoute == DSHModelRoute(provider: "deepseek-official", model: "deepseek-flash")
        && catalog.gateway == .none, "Read the effective default from the installed SDK")
    try await DSHModelSelectionTests.run(in: folder, environment: env)

    let schema = AgentToolDescriptor(
      name: "get_note", description: "Read the note for this turn.",
      inputSchema: ["type": .string("object"), "properties": .object([:])])
    var tools = AgentToolbox()
    let calls = Calls()
    tools.register(schema) { _ in
      await calls.record()
      return "checked-by-workspace"
    }
    let first = try await runtime.run(turn("ask-for-note"), tools: tools)
    try expect(
      first == "checked-by-workspace", "Deliver the real workspace tool result to the model")
    let second = try await runtime.run(turn("resume-this-turn", resume: true), tools: .init())
    try expect(second == first, "Restore prior evidence without re-registering the previous tool")
    try expect(await calls.count == 1, "Tool executes exactly once")
    struct Observation: Decodable {
      let tools: [String]
      let persona: Bool
      let evidence: Bool
      let resumed: Bool
      let ideaTitle: Bool
    }
    let trace = try Data(contentsOf: observed).split(separator: 10).map {
      try JSONDecoder().decode(Observation.self, from: Data($0))
    }
    try expect(
      trace.first?.tools == ["mcp__redraft__get_note"] && trace.allSatisfy(\.persona),
      "Expose the registered workspace tool and author's agent identity")
    try expect(
      trace.last?.tools == [] && trace.last?.resumed == true && trace.last?.evidence == true,
      "Resume in another DSH process with only the new tool snapshot")
    let suggested = try await IdeaTitleSuggestion.generate(
      from: "河岸标题探针：我想写一写早晨走过河岸时听见的声音。", using: runtime)
    try expect(suggested == "清晨的河岸", "The SDK returns a short plain idea title")
    let titleTrace = try Data(contentsOf: observed).split(separator: 10).map {
      try JSONDecoder().decode(Observation.self, from: Data($0))
    }
    try expect(
      titleTrace.last?.ideaTitle == true && titleTrace.last?.tools == [],
      "The title request contains the original idea and exposes no workspace tools")
    do {
      _ = try await runtime.run(
        turn("never", resume: true, sessionID: "session-\(UUID())"), tools: .init())
      throw Failure(message: "A missing persisted session was silently created")
    } catch AgentRuntimeError.sessionMissing {}

    var delayed = AgentToolbox()
    let started = Calls()
    let finished = Calls()
    delayed.register(schema) { _ in
      await started.record()
      try await Task.sleep(for: .seconds(30))
      await finished.record()
      return "checked-by-workspace"
    }
    let newTurn = turn("cancel-this-turn", sessionID: "session-\(UUID())")
    let client = runtime
    let toolbox = delayed
    let work = Task { try await client.run(newTurn, tools: toolbox) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(12))
    while await started.count == 0, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(30))
    }
    work.cancel()
    do {
      _ = try await work.value
      throw Failure(message: "Cancellation delivered a late reply")
    } catch is CancellationError {}
    let starts = await started.count
    let finishes = await finished.count
    try expect(starts == 1 && finishes == 0, "Cancel the in-flight workspace callback")
    print("DSHRuntimeTests passed")
  }

}
