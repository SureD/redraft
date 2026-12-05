import Foundation
import PersonalAgentKit
import RedraftCore

@main
struct WritingEnvironmentTests {
  private struct Failure: Error { let reason: String }

  static func require(_ value: Bool, _ reason: String) throws {
    if !value { throw Failure(reason: reason) }
  }

  static func main() async throws {
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    let store = PersonalAgentProfileStore(directory: temp)
    var profile = try store.load()
    try require(try store.load() == profile, "Persistent identity")
    profile.name = "青禾"
    profile.authorNotes = "保留引文原话"
    try store.save(profile)
    let second = PersonalAgentProfileStore(directory: temp)
    try require(try second.load() == profile, "Human-readable profile survives reopening")
    let body = String(repeating: "📚", count: 7200)
    let first = DocumentBlock(text: .init(string: body))
    let last = DocumentBlock(text: .init(string: "另一段材料"))
    let article = Article(title: "试读", blocks: [first, last])
    var extensions = WritingAgentExtensions()
    extensions.context.register("audience") { _ in .string("第一次读这本书的人") }
    extensions.register(
      .init(
        name: "reader_guide", description: "读取本稿的读者指南",
        inputSchema: [
          "type": .string("object"), "properties": .object([:]),
        ])
    ) { snapshot, _ in
      guard let title = snapshot.article?.title else { throw AgentToolError.unavailable }
      return "《" + title + "》的读者希望第一次出现的术语附有解释。"
    }
    let explicit = WritingEnvironment(
      context: .init(profile: profile, article: article, selection: "所选摘录"),
      extensions: extensions)
    try require(
      explicit.contextSummary.contains("第一次读这本书的人")
        && explicit.tools.descriptors.contains(where: { $0.name == "reader_guide" }),
      "Host injects author-defined context and capabilities")
    let guide = try await explicit.tools.call("reader_guide", arguments: [:])
    try require(guide.contains("《试读》"), "Registered tool receives this manuscript snapshot")
    try require(
      explicit.contextSummary.contains("所选摘录") && !explicit.contextSummary.contains(body),
      "On-demand manuscript")
    try require(
      explicit.instructions.contains("青禾") && explicit.instructions.contains("保留引文原话"),
      "Identity and memory reach runtime")
    struct Page: Decodable {
      struct Block: Decodable { let text: String }
      let blocks: [Block]
      let nextCursor: Int?
    }
    func page(_ cursor: Int) async throws -> Page {
      let json = try await explicit.tools.call(
        "read_manuscript", arguments: ["cursor": .number(Double(cursor))])
      let decoder = JSONDecoder()
      decoder.keyDecodingStrategy = .convertFromSnakeCase
      return try decoder.decode(Page.self, from: Data(json.utf8))
    }
    let head = try await page(0)
    guard let next = head.nextCursor else { throw Failure(reason: "Expected another page") }
    let tail = try await page(next)
    try require(
      (head.blocks + tail.blocks).map(\.text).joined() == body + "另一段材料",
      "Paging preserves Unicode text")
    let note: [String: AgentJSON] = [
      "block_id": .string(last.id.uuidString), "quote": .string("材料"), "message": .string("请核对"),
    ]
    _ = try await explicit.tools.call("leave_note", arguments: note)
    var invented = note
    invented["quote"] = .string("没有这句")
    do {
      _ = try await explicit.tools.call("leave_note", arguments: invented)
      throw Failure(reason: "Invented anchors must fail")
    } catch AgentToolError.invalidArguments {}
    let candidate = "以后引用 保留原文"
    _ = try await explicit.tools.call(
      "propose_memory", arguments: ["text": .string(" 以后引用\n保留原文 ")])
    try require(
      await explicit.artifacts().last == .memory(candidate)
        && (try second.load().authorNotes) == "保留引文原话",
      "Agent proposals do not write personal memory")
    let draft = AgentDraft(title: "新稿", markdown: "新的内容。")
    _ = try await explicit.tools.call(
      "propose_draft",
      arguments: ["title": .string(draft.title), "markdown": .string(draft.markdown)])
    try require(await explicit.artifacts().last == .draft(draft), "Proposed independent draft")
    try await revisionContract(profile: profile, longArticle: article)
    print("Writing environment: profile, scope, lazy context, tool validation and proposals passed")
  }

  private static func revisionContract(profile: PersonalAgentProfile, longArticle: Article)
    async throws
  {
    let env = ManuscriptRevisionEnvironment(profile: profile, article: longArticle)
    try require(
      env.tools.descriptors.map(\.name) == ["read_manuscript", "propose_revision"],
      "Full revision tool scope")
    let summary: [String: AgentJSON] = [
      "summary": .string("文章叙述一段读书经历。"), "corrections": .array([]),
    ]
    func rejects(_ label: String, _ op: () async throws -> Void) async throws {
      do { try await op() } catch { return }
      throw Failure(reason: label)
    }
    try await rejects("Cannot skip full reading") {
      _ = try await env.tools.call("propose_revision", arguments: summary)
    }
    try await rejects("Cannot skip unread pages") {
      _ = try await env.tools.call("read_manuscript", arguments: ["cursor": .number(6500)])
    }
    let page = try await env.tools.call("read_manuscript", arguments: [:])
    let json = try JSONDecoder().decode([String: AgentJSON].self, from: Data(page.utf8))
    guard let next = json["next_cursor"] else { throw Failure(reason: "Expected a second page") }
    try await rejects("First page is insufficient") {
      _ = try await env.tools.call("propose_revision", arguments: summary)
    }
    _ = try await env.tools.call("read_manuscript", arguments: ["cursor": next])
    _ = try await env.tools.call("propose_revision", arguments: summary)
    try require(
      await env.revision()?.corrections.isEmpty == true,
      "Revised without corrections is distinct from missing output")

    let parent = UUID()
    let nested = UUID()
    let quoted = UUID()
    let jsonBlocks = """
      [{"id":"\(parent)","type":"heading","props":{"level":2},"content":[
        {"type":"text","text":"作者说“原原话”。再再看，","styles":{}},
        {"type":"link","href":"https://example.org/book","content":[
          {"type":"text","text":"链街","styles":{"bold":true,"textColor":"orange"}}]},
        {"type":"text","text":" 保畄","styles":{"code":true}}],
        "children":[{"id":"\(nested)","type":"checkListItem","props":{"checked":true},
          "content":[{"type":"text","text":"😀abcabcbbb e\\u0301","styles":{}}],"children":[]}]},
       {"id":"\(quoted)","type":"quote","props":{},"content":"引文原句","children":[]}]
      """
    let blocks = try BlockNoteDocument.decode(Data(jsonBlocks.utf8), previous: []) { _ in nil }
    let image = DocumentBlock(image: .init(data: Data([1, 2, 3]), caption: "图注"))
    let table = DocumentBlock(table: .init(rows: [["表头"], ["数据"]]))
    let original = Article(title: "手札", blocks: blocks + [image, table], marks: [parent: "作者的批注"])
    let isolated = ManuscriptRevisionEnvironment(profile: profile, article: original)
    _ = try await isolated.tools.call("read_manuscript", arguments: [:])
    func proposal(_ block: UUID, _ quote: String, _ replacement: String) -> AgentJSON {
      .object([
        "block_id": .string(block.uuidString), "quote": .string(quote),
        "replacement": .string(replacement),
      ])
    }
    func submit(_ corrections: [AgentJSON]) async throws {
      _ = try await isolated.tools.call(
        "propose_revision",
        arguments: [
          "summary": .string("作者记述了读书时摘抄与查阅资料的经过。"), "corrections": .array(corrections),
        ])
    }
    for invalid in [
      [proposal(nested, "bb", "b")], [proposal(nested, "abc", "ABC")], [proposal(nested, "é", "e")],
      [proposal(nested, "\u{301}", "x")], [proposal(UUID(), "再再", "再")],
      [proposal(image.id, "图注", "插图")], [proposal(table.id, "表头", "字段")],
      [proposal(quoted, "原句", "改句")], [proposal(parent, "原原话", "原话")],
      [proposal(parent, "保畄", "保留")], [proposal(parent, "看，链街", "阅链接")],
      [proposal(parent, "再再看", "再看"), proposal(parent, "再看，", "再看。")],
    ] {
      try await rejects("Reject invalid, ambiguous, overlapping or protected sources") {
        try await submit(invalid)
      }
      try require(
        await isolated.revision() == nil, "An invalid batch must not publish a partial revision")
    }
    let good = [proposal(parent, "再再看", "再看"), proposal(parent, "链街", "链接")]
    try await submit(good)
    try await submit(good)
    guard let revision = await isolated.revision() else {
      throw Failure(reason: "No valid revision")
    }
    let copyID = UUID()
    let copy = try revision.revisedArticle(from: original, id: copyID)
    try require(
      copy.id == copyID && copy.revisionID != original.revisionID && copy.source == .ai
        && copy.title == "手札（修订稿）" && copy.marks.isEmpty && original.marks.count == 1,
      "Independent copy identity")
    try require(
      copy.blocks.map(\.id) == original.blocks.map(\.id)
        && copy.blocks[1...] == original.blocks[1...],
      "Unchanged subtree, quote, image and table data remain intact")
    try require(
      copy.blocks[0].plainText == "作者说“原原话”。再看，链接 保畄"
        && original.blocks[0].plainText == "作者说“原原话”。再再看，链街 保畄", "Only anchored occurrences changed"
    )
    let encoded = try BlockNoteDocument.encode(copy.blocks)
    let rendered = try JSONSerialization.jsonObject(with: encoded) as? [[String: Any]]
    let pieces = rendered?.first?["content"] as? [[String: Any]]
    let link = pieces?.first(where: { $0["type"] as? String == "link" })
    let linked = (link?["content"] as? [[String: Any]])?.first
    let style = linked?["styles"] as? [String: Any]
    try require(
      link?["href"] as? String == "https://example.org/book" && linked?["text"] as? String == "链接"
        && style?["bold"] as? Bool == true && style?["textColor"] as? String == "orange",
      "Edited link keeps its exact href and supported inline styles")
    try require(
      (pieces?.last?["styles"] as? [String: Any])?["code"] as? Bool == true,
      "Adjacent inline code remains intact")
    try require(
      (rendered?.first?["children"] as? [[String: Any]])?.first?["type"] as? String
        == "checkListItem",
      "Preserve nesting and task-list structure")
    let longer = DocumentBlock(
      text: .init(
        string: "😀删去这个词，保留加粗。",
        runs: [
          .init(range: NSRange(location: 10, length: 2), style: .init(bold: true))
        ]))
    let removal = ManuscriptRevision(
      summary: "保留加粗部分。",
      corrections: [
        .init(blockID: longer.id, quote: "删去这个词，", replacement: "")
      ])
    let shortened = try removal.revisedArticle(
      from: Article(title: "字形", blocks: [longer]), id: UUID())
    try require(
      shortened.blocks[0].plainText == "😀保留加粗。"
        && shortened.blocks[0].text.runs.first?.range == NSRange(location: 4, length: 2),
      "Empty replacements shift following UTF-16 style runs by the deleted length")
    let restored = try JSONDecoder().decode(
      ManuscriptRevision.self, from: JSONEncoder().encode(revision))
    try require(restored == revision, "Round-trip the compact revision")
  }
}
