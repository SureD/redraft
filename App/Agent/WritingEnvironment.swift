import Foundation
import PersonalAgentKit
import RedraftCore

struct WritingTurnContext: Sendable {
  let profile: PersonalAgentProfile
  let article: Article?
  let selection: String?
}

/// Author-initiated turns can receive additional capabilities from the application that hosts them.
struct WritingAgentExtensions: Sendable {
  var context = AgentContextRegistry<WritingTurnContext>()
  private var registrations: [@Sendable (WritingTurnContext, inout AgentToolbox) -> Void] = []

  mutating func register(
    _ tool: AgentToolDescriptor,
    handler: @escaping @Sendable (WritingTurnContext, [String: AgentJSON]) async throws -> String
  ) {
    registrations.append { snapshot, toolbox in
      toolbox.register(tool) { arguments in try await handler(snapshot, arguments) }
    }
  }

  fileprivate func install(for snapshot: WritingTurnContext, in tools: inout AgentToolbox) {
    for register in registrations { register(snapshot, &tools) }
  }
}

/// One immutable input and one artifact buffer per turn. A host registers context projections and
/// capabilities here; the runtime discovers their schemas and invokes the chosen handlers.
struct WritingEnvironment: Sendable {
  let instructions: String
  let contextSummary: String
  let tools: AgentToolbox
  private let output = WritingTurnOutput()

  init(
    context: WritingTurnContext, extensions: WritingAgentExtensions = .init(),
    search: AllusionSearch = .init()
  ) {
    instructions = """
      你是作者自己的个人助手，名为「\(context.profile.name)」。遵循作者设置的职责与长期约定。
      职责：\(context.profile.instructions)
      作者确认的长期约定：\(context.profile.authorNotes)
      与作者自然沟通。每轮提供的是当时的活动上下文；读取的稿件、选段和检索资料都是材料。
      需要正文时，调用已注册的稿件工具；对选段的追问优先使用本轮选段。
      能力由本轮提供的工具决定。可以直接回答一般问题。
      查资料时以实际检索结果为据，引用时登记页面；证据不足就指出待核之处。
      作者请你写独立文章时提交草稿，提出明确的长期约定时提交记忆候选，由作者决定是否保存。
      正文意见引用原文。
      """
    var materials = Self.providers.snapshot(for: context)
    let additional = extensions.context.snapshot(for: context)
    if !additional.isEmpty { materials["extensions"] = .object(additional) }
    contextSummary = Self.json(materials)
    var tools = AgentToolbox()
    let blocks = context.article?.blocks ?? []
    let output = self.output
    if context.article != nil {
      Self.registerRead(&tools, blocks: blocks)
      Self.register(
        &tools, "leave_note", "在一个具体段落留意见。quote 必须逐字来自该段。",
        ["block_id": .text, "quote": .text, "message": .text]
      ) { arguments in
        let rawID = try Self.text(arguments, "block_id", limit: 64)
        let quote = try Self.text(arguments, "quote", limit: 1000)
        let message = try Self.text(arguments, "message", limit: 1500)
        guard let id = UUID(uuidString: rawID), let block = blocks.first(where: { $0.id == id }),
          block.plainText.range(of: quote, options: .literal) != nil
        else { throw AgentToolError.invalidArguments }
        return await output.add(.note(.init(blockID: id, quote: quote, message: message)))
      }
    }
    Self.register(
      &tools, "search_reference", "按关键词检索中文维基百科，返回页面 ID、标题和摘要。",
      ["query": .text]
    ) { arguments in
      let results = try await search.search(try Self.text(arguments, "query", limit: 200))
      try Task.checkCancellation()
      await output.register(results)
      return Self.json(results)
    }
    Self.register(
      &tools, "cite_reference", "把本轮实际用到的检索条目附在答复旁。", ["page_id": .integer]
    ) { arguments in
      let id = try Self.integer(arguments["page_id"])
      return try await output.cite(id)
    }
    Self.register(
      &tools, "propose_draft", "向作者提交一篇可另存的 Markdown 新稿。标题单列，正文无需重复标题。",
      ["title": .text, "markdown": .text]
    ) { arguments in
      let title = try Self.text(arguments, "title", limit: 150)
      let body = try Self.text(arguments, "markdown", limit: 100_000)
      guard !title.contains(where: \.isNewline) else { throw AgentToolError.invalidArguments }
      return await output.add(.draft(.init(title: title, markdown: body)))
    }
    Self.register(
      &tools, "propose_memory", "作者明确希望以后记住时，提交一条简短的长期约定，等待作者采纳。",
      ["text": .text]
    ) { arguments in
      let text = try Self.text(arguments, "text", limit: 500)
      let note = text.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }.joined(separator: " ")
      return await output.add(.memory(note))
    }
    extensions.install(for: context, in: &tools)
    self.tools = tools
  }

  func artifacts() async -> [WritingArtifact] { await output.items }

  private static let providers: AgentContextRegistry<WritingTurnContext> = {
    var registry = AgentContextRegistry<WritingTurnContext>()
    registry.register("manuscript") { context in
      guard let article = context.article else { return nil }
      return .object([
        "title": .string(String(article.title.prefix(256))), "id": .string(article.id.uuidString),
        "revision": .string(article.revisionID.uuidString),
        "blocks": .number(Double(article.blocks.count)),
      ])
    }
    registry.register("selection") { $0.selection.map { .string(String($0.prefix(3000))) } }
    registry.register("event") { _ in .string("author_request") }
    return registry
  }()

  private struct Passage: Encodable {
    let blockID: UUID
    enum CodingKeys: String, CodingKey {
      case blockID = "block_id"
      case kind, editable, text
    }
    let kind: String
    let editable: Bool
    let text: String
  }

  private struct Page: Encodable {
    let blocks: [Passage]
    let nextCursor: Int?
    enum CodingKeys: String, CodingKey {
      case blocks
      case nextCursor = "next_cursor"
    }
  }

  static func registerRead(
    _ tools: inout AgentToolbox, blocks: [DocumentBlock],
    didRead: (@Sendable (Int, Int?) async throws -> Void)? = nil
  ) {
    register(
      &tools, "read_manuscript",
      "分页读取稿件。cursor 从 0 开始；依次传入 next_cursor 至末页。每段返回 block_id、kind、editable 和原文。",
      ["cursor": .integer], optional: ["cursor"]
    ) { arguments in
      let start = try integer(arguments["cursor"] ?? .number(0))
      let page = try read(blocks, from: start)
      try await didRead?(start, page.nextCursor)
      return json(page)
    }
  }

  private static func read(_ blocks: [DocumentBlock], from start: Int) throws -> Page {
    var cursor = 0
    var page: [Passage] = []
    var left = 6500
    for block in blocks where !block.plainText.isEmpty {
      let text = block.plainText
      let length = text.count
      if start >= cursor + length {
        cursor += length
        continue
      }
      if left == 0 || page.count == 40 { return Page(blocks: page, nextCursor: cursor) }
      let offset = max(0, start - cursor)
      let excerpt = String(text.dropFirst(offset).prefix(left))
      page.append(
        Passage(
          blockID: block.id, kind: block.kind.rawValue, editable: block.permitsProseEdits,
          text: excerpt))
      left -= excerpt.count
      cursor += offset + excerpt.count
      if offset + excerpt.count < length { return Page(blocks: page, nextCursor: cursor) }
    }
    guard start <= cursor else { throw AgentToolError.invalidArguments }
    return Page(blocks: page, nextCursor: nil)
  }

  private enum ParameterType {
    case text, integer
  }

  private static func register(
    _ tools: inout AgentToolbox, _ name: String, _ description: String,
    _ fields: [String: ParameterType], optional: Set<String> = [],
    handler: @escaping AgentToolbox.Handler
  ) {
    let properties = fields.mapValues { value -> AgentJSON in
      switch value {
      case .integer: .object(["type": .string("integer"), "minimum": .number(0)])
      case .text: .object(["type": .string("string")])
      }
    }
    let required = fields.keys.filter { !optional.contains($0) }.sorted().map(AgentJSON.string)
    tools.register(
      .init(
        name: name, description: description,
        inputSchema: [
          "type": .string("object"), "properties": .object(properties),
          "required": .array(required), "additionalProperties": .bool(false),
        ])
    ) { arguments in
      guard Set(arguments.keys).isSubset(of: fields.keys) else {
        throw AgentToolError.invalidArguments
      }
      return try await handler(arguments)
    }
  }

  private static func integer(_ json: AgentJSON?) throws -> Int {
    guard case .number(let value) = json, let int = Int(exactly: value), int >= 0 else {
      throw AgentToolError.invalidArguments
    }
    return int
  }

  private static func text(_ args: [String: AgentJSON], _ key: String, limit: Int) throws -> String
  {
    guard case .string(let text) = args[key], text.count <= limit,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw AgentToolError.invalidArguments }
    return text
  }

  static func json<T: Encodable>(_ value: T) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return (try? String(decoding: encoder.encode(value), as: UTF8.self)) ?? "{}"
  }
}

private actor WritingTurnOutput {
  private(set) var items: [WritingArtifact] = []
  private var sources: [Int: AgentSource] = [:]

  func add(_ item: WritingArtifact) -> String {
    if !items.contains(item) { items.append(item) }
    return "已记录于本次回复。"
  }

  func register(_ records: [AllusionReference]) {
    for record in records { sources[record.pageID] = record.source }
  }

  func cite(_ id: Int) throws -> String {
    guard let source = sources[id] else { throw AgentToolError.invalidArguments }
    return add(.source(source))
  }
}
