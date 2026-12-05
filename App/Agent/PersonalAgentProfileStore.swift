import Foundation

/// The same personal identity is used for every manuscript folder on this Mac.
struct PersonalAgentProfileStore: Sendable {
  let directory: URL

  init(directory: URL? = nil) {
    self.directory =
      directory
      ?? FileManager.default.homeDirectoryForCurrentUser
      .appendingPathComponent(
        "Library/Application Support/Redraft/Personal Agent", isDirectory: true)
  }

  var file: URL { directory.appendingPathComponent("profile.json") }

  func load() throws -> PersonalAgentProfile {
    do { return try read() } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
    }
    try prepareDirectory()
    let profile = PersonalAgentProfile(
      id: UUID(), name: "Draft 助手", instructions: "与我一起推敲文字、查找资料，帮助我完成交给你的事。",
      authorNotes: "")
    // Publish a complete file without replacing an identity created by another app instance.
    let staging = directory.appendingPathComponent(UUID().uuidString)
    try encoded(profile).write(to: staging, options: .atomic)
    defer { try? FileManager.default.removeItem(at: staging) }
    do {
      try FileManager.default.linkItem(at: staging, to: file)
    } catch let error as CocoaError where error.code == .fileWriteFileExists {}
    return try read()
  }

  func save(_ profile: PersonalAgentProfile) throws {
    try prepareDirectory()
    // An unreadable or replaced identity needs attention before changing it.
    let previous = try load()
    guard previous.id == profile.id else { throw ProfileError.identityChanged }
    try encoded(profile).write(to: file, options: .atomic)
  }

  private func prepareDirectory() throws {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
  }

  private func read() throws -> PersonalAgentProfile {
    let profile = try JSONDecoder().decode(PersonalAgentProfile.self, from: Data(contentsOf: file))
    try validate(profile)
    return profile
  }

  private func validate(_ profile: PersonalAgentProfile) throws {
    guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      profile.name.count <= 80, profile.instructions.count <= 4000,
      profile.authorNotes.count <= 6000
    else { throw ProfileError.invalid }
  }

  private func encoded(_ profile: PersonalAgentProfile) throws -> Data {
    try validate(profile)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(profile)
  }

  private enum ProfileError: LocalizedError {
    case invalid, identityChanged
    var errorDescription: String? {
      switch self {
      case .invalid: "请填写 1–80 字的助手名称。职责最多 4,000 字，长期约定最多 6,000 字。"
      case .identityChanged: "个人助手的身份已变化，请重新打开设置。"
      }
    }
  }
}
