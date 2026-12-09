import Combine
import Foundation

struct IdeaDraftLink: Codable, Equatable {
  let folder: URL
  let hasCreatedDraft: Bool
}

struct IdeaEntry: Codable, Equatable, Identifiable {
  let id: UUID
  let text: String
  let createdAt: Date
  let updatedAt: Date
  fileprivate(set) var draftLink: IdeaDraftLink? = nil
}

@MainActor
final class IdeaStore: ObservableObject {
  enum Issue: Equatable {
    case load, draftWrite, save
  }

  enum SyncIssue: Equatable {
    case chooseFolder, write
  }

  enum LinkError: LocalizedError {
    case missingIdea, invalidFolder, missingReservation

    var errorDescription: String? {
      switch self {
      case .missingIdea: "找不到要关联的灵感。"
      case .invalidFolder: "请选择本机的稿件文件夹。"
      case .missingReservation: "这条灵感还没有关联稿件文件夹。"
      }
    }
  }

  private struct State: Codable, Equatable {
    var version = 2
    var entries: [IdeaEntry] = []
    var newDraft = ""
  }

  private struct FileVersion: Decodable {
    let version: Int
  }

  private struct LegacyState: Decodable {
    let entries: [IdeaEntry]
    let newDraft: String
    let edits: [IdeaEntry.ID: String]
    var selectedEntryID: IdeaEntry.ID?

    func migrated() throws -> State {
      let entryIDs = Set(entries.map(\.id))
      guard selectedEntryID.map(entryIDs.contains) ?? true,
        entryIDs.isSuperset(of: edits.keys)
      else { throw CocoaError(.fileReadCorruptFile) }

      var parts = newDraft.isEmpty ? [] : [newDraft]
      var seen = Set(parts)
      let editOrder = [selectedEntryID].compactMap { $0 } + entries.map(\.id)
      for id in editOrder {
        if let edit = edits[id], !edit.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          seen.insert(edit).inserted
        {
          parts.append(edit)
        }
      }
      return State(entries: entries, newDraft: parts.joined(separator: "\n\n"))
    }
  }

  @Published private var state = State()
  @Published private(set) var issue: Issue?
  @Published var syncIssue: SyncIssue?
  private let fileURL: URL
  private var durableState = State()
  private var durableData: Data?
  private var failedSaveFolder: URL?

  var entries: [IdeaEntry] { state.entries }
  var draftText: String { state.newDraft }
  var hasUnpersistedChanges: Bool { state != durableState }

  var canSave: Bool {
    issue != .load && !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  convenience init() {
    #if DEBUG
      if let path = ProcessInfo.processInfo.environment["REDRAFT_IDEAS_PATH"], path.hasPrefix("/") {
        self.init(fileURL: URL(fileURLWithPath: path))
        return
      }
    #endif
    self.init(
      fileURL: FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Redraft/Ideas/state.json"))
  }

  init(fileURL: URL) {
    self.fileURL = fileURL
    load()
  }

  func updateDraft(_ text: String) {
    guard issue != .load, text != draftText else { return }
    state.newDraft = text
    if issue == .save {
      failedSaveFolder = nil
      issue = nil
    }
    checkpointDraft()
  }

  @discardableResult
  func save(to folder: URL? = nil) -> IdeaEntry? {
    guard canSave else { return nil }
    let now = Date()
    do {
      let entry = IdeaEntry(
        id: UUID(), text: draftText, createdAt: now, updatedAt: now,
        draftLink: try folder.map(pendingLink(in:)))
      var next = state
      next.newDraft = ""
      next.entries.insert(entry, at: 0)
      try persist(next)
      state = next
      failedSaveFolder = nil
      issue = nil
      return entry
    } catch {
      failedSaveFolder = folder
      issue = .save
      return nil
    }
  }

  func pendingDrafts(in folder: URL) -> [IdeaEntry] {
    guard folder.isFileURL, folder.path.hasPrefix("/") else { return [] }
    let folderPath = folder.standardizedFileURL.path
    return entries.reversed().filter { entry in
      guard let link = entry.draftLink else { return true }
      return !link.hasCreatedDraft && link.folder.path == folderPath
    }
  }

  func reserveDraft(for ideaID: IdeaEntry.ID, in folder: URL) throws -> IdeaDraftLink {
    let index = try index(of: ideaID)
    if let link = entries[index].draftLink { return link }
    let link = try pendingLink(in: folder)
    try persistDraftLink(link, at: index)
    return link
  }

  func markDraftCreated(for ideaID: IdeaEntry.ID) throws {
    let index = try index(of: ideaID)
    guard let link = entries[index].draftLink else { throw LinkError.missingReservation }
    guard !link.hasCreatedDraft else { return }
    try persistDraftLink(IdeaDraftLink(folder: link.folder, hasCreatedDraft: true), at: index)
  }

  func retry() {
    switch issue {
    case .load: load()
    case .draftWrite: checkpointDraft()
    case .save: save(to: failedSaveFolder)
    case nil: break
    }
  }

  @discardableResult
  func checkpointDraft() -> Bool {
    guard issue != .load else { return false }
    do {
      if hasUnpersistedChanges { try persist(state) }
      if issue == .draftWrite { issue = nil }
      return true
    } catch {
      issue = .draftWrite
      return false
    }
  }

  private func index(of id: IdeaEntry.ID) throws -> Int {
    guard let index = entries.firstIndex(where: { $0.id == id }) else {
      throw LinkError.missingIdea
    }
    return index
  }

  private func pendingLink(in folder: URL) throws -> IdeaDraftLink {
    guard folder.isFileURL, folder.path.hasPrefix("/") else { throw LinkError.invalidFolder }
    return IdeaDraftLink(folder: folder.standardizedFileURL, hasCreatedDraft: false)
  }

  private func persistDraftLink(_ link: IdeaDraftLink, at index: Int) throws {
    var next = state
    next.entries[index].draftLink = link
    try persist(next)
    state = next
    if issue == .draftWrite { issue = nil }
  }

  private func load() {
    do {
      let data = try readData(at: fileURL)
      let loaded = try data.map(decode) ?? State()
      state = loaded
      durableState = loaded
      durableData = data
      issue = nil
    } catch {
      issue = .load
    }
  }

  private func decode(_ data: Data) throws -> State {
    let decoder = JSONDecoder()
    let loaded: State
    switch try decoder.decode(FileVersion.self, from: data).version {
    case 1: loaded = try decoder.decode(LegacyState.self, from: data).migrated()
    case 2: loaded = try decoder.decode(State.self, from: data)
    default: throw CocoaError(.fileReadCorruptFile)
    }
    guard Set(loaded.entries.map(\.id)).count == loaded.entries.count,
      loaded.entries.compactMap(\.draftLink).allSatisfy({
        $0.folder.isFileURL && $0.folder.path.hasPrefix("/")
          && $0.folder == $0.folder.standardizedFileURL
      })
    else { throw CocoaError(.fileReadCorruptFile) }
    return loaded
  }

  private func persist(_ next: State) throws {
    let data = try JSONEncoder().encode(next)
    try FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let coordinator = NSFileCoordinator()
    var coordinationError: NSError?
    var writeResult: Result<Void, Error>?
    coordinator.coordinate(
      writingItemAt: fileURL, options: .forReplacing, error: &coordinationError
    ) {
      url in
      writeResult = Result {
        // Another process or a restored file may contain ideas this instance has never seen.
        guard try readData(at: url) == durableData else { throw CocoaError(.fileWriteFileExists) }
        try data.write(to: url, options: .atomic)
      }
    }
    if let coordinationError { throw coordinationError }
    guard let writeResult else { throw CocoaError(.fileWriteUnknown) }
    try writeResult.get()
    durableState = next
    durableData = data
  }

  private func readData(at url: URL) throws -> Data? {
    do {
      return try Data(contentsOf: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return nil
    }
  }
}
