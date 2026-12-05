import Foundation

public struct PersonalAgentProfile: Codable, Equatable, Sendable {
  public let id: UUID
  public var name: String
  public var instructions: String
  public var authorNotes: String

  public init(id: UUID, name: String, instructions: String, authorNotes: String) {
    self.id = id
    self.name = name
    self.instructions = instructions
    self.authorNotes = authorNotes
  }
}
