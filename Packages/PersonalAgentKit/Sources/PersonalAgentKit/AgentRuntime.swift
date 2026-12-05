import Foundation

/// The host supplies the same session ID when resuming and owns the mapping to a conversation.
/// A return value signifies a completed turn. Failures or cancellation must never fabricate a reply.
public protocol AgentRuntime: Sendable {
  var identifier: String { get }
  func run(_ turn: AgentTurn, tools: AgentToolbox) async throws -> String
}

public enum AgentRuntimeError: Error, Sendable {
  /// Only a confirmed missing native session can trigger a new binding with portable history.
  case sessionMissing
}

public struct AgentTurn: Sendable {
  public let sessionID: String
  public let resume: Bool
  public let instructions: String
  public let prompt: String
  public let storage: URL
  public let workspace: URL

  public init(
    sessionID: String, resume: Bool, instructions: String, prompt: String, storage: URL,
    workspace: URL
  ) {
    self.sessionID = sessionID
    self.resume = resume
    self.instructions = instructions
    self.prompt = prompt
    self.storage = storage
    self.workspace = workspace
  }
}

/// Typed boundary for JSON tool schemas and invocation arguments.
public enum AgentJSON: Codable, Equatable, Sendable {
  case string(String)
  case number(Double)
  case bool(Bool)
  case array([Self])
  case object([String: Self])
  case null

  public init(from decoder: Decoder) throws {
    let c = try decoder.singleValueContainer()
    if c.decodeNil() {
      self = .null
    } else if let value = try? c.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? c.decode(String.self) {
      self = .string(value)
    } else if let value = try? c.decode(Double.self) {
      self = .number(value)
    } else if let values = try? c.decode([Self].self) {
      self = .array(values)
    } else {
      self = .object(try c.decode([String: Self].self))
    }
  }

  public func encode(to encoder: Encoder) throws {
    var c = encoder.singleValueContainer()
    switch self {
    case .string(let value): try c.encode(value)
    case .number(let value): try c.encode(value)
    case .bool(let value): try c.encode(value)
    case .array(let values): try c.encode(values)
    case .object(let values): try c.encode(values)
    case .null: try c.encodeNil()
    }
  }
}

public struct AgentToolDescriptor: Sendable, Codable, Equatable {
  public let name: String
  public let description: String
  public let inputSchema: [String: AgentJSON]

  public init(name: String, description: String, inputSchema: [String: AgentJSON]) {
    self.name = name
    self.description = description
    self.inputSchema = inputSchema
  }
}

/// A turn receives a snapshot of the registered tools. The descriptors shown to the model
/// and the handlers it can invoke always come from the same registry.
public struct AgentToolbox: Sendable {
  public typealias Handler = @Sendable ([String: AgentJSON]) async throws -> String
  public private(set) var descriptors: [AgentToolDescriptor] = []
  private var handlers: [String: Handler] = [:]

  public init() {}

  public mutating func register(_ descriptor: AgentToolDescriptor, handler: @escaping Handler) {
    precondition(handlers[descriptor.name] == nil, "Duplicate registered tool")
    descriptors.append(descriptor)
    handlers[descriptor.name] = handler
  }

  public func call(_ name: String, arguments: [String: AgentJSON]) async throws -> String {
    try Task.checkCancellation()
    guard let handler = handlers[name] else { throw AgentToolError.unknownTool }
    return try await handler(arguments)
  }
}

public enum AgentToolError: LocalizedError {
  case unknownTool, invalidArguments, unavailable

  public var errorDescription: String? {
    switch self {
    case .unknownTool: "本次任务没有注册此工具。"
    case .invalidArguments: "工具参数不符合要求，请检查工具说明。"
    case .unavailable: "当前上下文不能执行此操作。"
    }
  }
}
