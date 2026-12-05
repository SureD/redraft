import Foundation
import PersonalAgentKit

typealias AgentRuntime = PersonalAgentKit.AgentRuntime
typealias AgentRuntimeError = PersonalAgentKit.AgentRuntimeError
typealias AgentTurn = PersonalAgentKit.AgentTurn
typealias AgentJSON = PersonalAgentKit.AgentJSON
typealias AgentToolbox = PersonalAgentKit.AgentToolbox
typealias AgentToolDescriptor = PersonalAgentKit.AgentToolDescriptor
typealias PersonalAgentProfile = PersonalAgentKit.PersonalAgentProfile

struct AgentFinding: Equatable, Hashable, Codable, Sendable {
  let blockID: UUID
  let quote: String
  let message: String
}

struct AgentSource: Equatable, Hashable, Codable, Sendable {
  let title: String
  let url: URL
}

struct AgentDraft: Equatable, Codable, Sendable {
  let title: String
  let markdown: String
}

enum WritingArtifact: Equatable, Codable, Sendable {
  case note(AgentFinding)
  case source(AgentSource)
  case draft(AgentDraft)
  case memory(String)
}
