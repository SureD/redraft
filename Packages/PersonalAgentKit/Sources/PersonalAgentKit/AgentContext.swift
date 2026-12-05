import Foundation

/// Providers project domain state into a single turn. Callers supply a checkpointed input.
/// Material passed through this channel is data, including text the author selected.
public struct AgentContextRegistry<Input: Sendable>: Sendable {
  private struct Entry: Sendable {
    let key: String
    let project: @Sendable (Input) -> AgentJSON?
  }
  private var entries: [Entry] = []

  public init() {}

  public mutating func register(_ key: String, project: @escaping @Sendable (Input) -> AgentJSON?) {
    precondition(!entries.contains { $0.key == key }, "Duplicate context provider")
    entries.append(.init(key: key, project: project))
  }

  public func snapshot(for input: Input) -> [String: AgentJSON] {
    var result: [String: AgentJSON] = [:]
    for entry in entries { result[entry.key] = entry.project(input) }
    return result
  }
}
