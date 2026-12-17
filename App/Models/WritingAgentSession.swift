import Combine
import CryptoKit
import Foundation
import OSLog
import PersonalAgentKit
import RedraftCore

@MainActor
final class WritingAgentSession: ObservableObject {
  @Published private(set) var profile: PersonalAgentProfile?
  @Published private(set) var historyError: String?
  @Published private(set) var backgroundEnabled: Bool
  @Published private(set) var manuscriptRevision: ManuscriptRevisionPreview?
  @Published private(set) var locatedBlockID: UUID?
  private(set) var locationRequest = 0

  @Published private var conversations: [String: WritingConversation] = [:]
  var exchanges: [WritingExchange] { conversations[thread]?.exchanges ?? [] }
  var isResponding: Bool { exchanges.last?.state == .running }

  private var document: Article?
  private var thread: String { document?.id.uuidString ?? "general" }
  private(set) var runtime: (any AgentRuntime)?
  private let extensions: WritingAgentExtensions
  private let delay: Duration
  private let preferences: UserDefaults
  private let profileStore: PersonalAgentProfileStore
  private let storage: WritingConversationStore
  private var pendingSave: Set<String> = []
  private var requests: [String: Task<Void, Never>] = [:]
  private var stopped = false
  private var revisionTask: Task<Void, Never>?
  private var isComposing = false
  private static let logger = Logger(subsystem: "dev.sured.Redraft", category: "ManuscriptRevision")
  private static let preference = "dshBackgroundChecksEnabled"

  init(
    runtime: (any AgentRuntime)?, delay: Duration, preferences: UserDefaults,
    library: URL?, profileStore: PersonalAgentProfileStore?,
    extensions: WritingAgentExtensions = .init()
  ) {
    if var dsh = runtime as? DSHAgentRuntime, let route = DSHModelRoute.load(from: preferences) {
      dsh.route = route
      self.runtime = dsh
    } else {
      self.runtime = runtime
    }
    self.extensions = extensions
    self.delay = delay
    self.preferences = preferences
    storage = WritingConversationStore(library: library)
    self.profileStore =
      profileStore
      ?? (library == nil
        ? PersonalAgentProfileStore(directory: storage.directory.appendingPathComponent("identity"))
        : PersonalAgentProfileStore())
    backgroundEnabled = preferences.object(forKey: Self.preference) as? Bool ?? true
    if runtime != nil { retryHistory() }
  }

  deinit {
    revisionTask?.cancel()
    for task in requests.values { task.cancel() }
    if storage.isTemporary { try? FileManager.default.removeItem(at: storage.directory) }
  }

  func retryHistory() {
    do {
      if profile == nil { profile = try profileStore.load() }
      guard let profile else { return }
      for key in Array(pendingSave) {
        if let value = conversations[key] {
          try storage.save(value, thread: key, profile: profile.id)
        }
        pendingSave.remove(key)
      }
      if conversations[thread] == nil {
        conversations[thread] = try storage.load(thread, profile: profile.id)
      }
      historyError = nil
    } catch { historyError = error.localizedDescription }
  }

  @discardableResult
  func saveProfile(_ changed: PersonalAgentProfile) -> Bool {
    do {
      try profileStore.save(changed)
      profile = changed
      historyError = nil
      scheduleRevision()
      return true
    } catch {
      historyError = error.localizedDescription
      return false
    }
  }

  func remember(_ note: String) {
    guard exchanges.contains(where: { $0.artifacts.contains(.memory(note)) }), var profile else {
      return
    }
    if profile.authorNotes.components(separatedBy: .newlines).contains(note) { return }
    profile.authorNotes = [profile.authorNotes, note].filter { !$0.isEmpty }.joined(separator: "\n")
    saveProfile(profile)
  }

  func update(_ next: Article?, isComposing: Bool = false) {
    let switched = document?.id != next?.id
    let changed = switched || document?.revisionID != next?.revisionID
    guard !stopped, changed || self.isComposing != isComposing else { return }
    self.isComposing = isComposing
    if changed { locatedBlockID = nil }
    document = next
    if switched, runtime != nil { retryHistory() }
    scheduleRevision()
  }

  func stop() {
    stopped = true
    revisionTask?.cancel()
    for key in Array(requests.keys) { cancel(key) }
  }

  func suggestIdeaTitle(from sourceText: String) async throws -> String? {
    guard !stopped, let runtime else { return nil }
    return try await IdeaTitleSuggestion.generate(from: sourceText, using: runtime)
  }

  private func write(_ value: WritingConversation, key: String) throws {
    guard let profile else { throw SessionError.unavailable }
    try storage.save(value, thread: key, profile: profile.id)
    conversations[key] = value
    pendingSave.remove(key)
  }

  @discardableResult
  func send(
    _ text: String, selection: String?, retry: Bool = false,
    checkpoint: @escaping @MainActor () async throws -> Void
  ) -> Bool {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !stopped, !isResponding else { return false }
    if conversations[thread] == nil || historyError != nil { retryHistory() }
    guard var journal = conversations[thread], let profile else { return false }
    let key = thread
    let entry: WritingExchange
    if retry, var last = journal.exchanges.last {
      switch last.state {
      case .failed, .interrupted: break
      default: return false
      }
      last.state = .running
      journal.exchanges[journal.exchanges.count - 1] = last
      entry = last
    } else {
      entry = WritingExchange(request: text, selection: selection)
      journal.exchanges.append(entry)
    }
    do { try write(journal, key: key) } catch {
      historyError = error.localizedDescription
      return false
    }
    guard let runtime else {
      finish(key, id: entry.id, state: .failed(SessionError.unavailable.localizedDescription))
      return true
    }
    revisionTask?.cancel()
    requests[key] = Task { [weak self] in
      do {
        try Task.checkCancellation()
        try await checkpoint()
        try Task.checkCancellation()
        guard let self else { return }
        guard thread == key else { throw CancellationError() }
        let environment = WritingEnvironment(
          context: .init(
            profile: profile, article: document, selection: entry.selection),
          extensions: extensions)
        let root = try storage.root(for: profile.id)
        let response = try await Self.run(
          entry, in: journal, environment: environment, runtime: runtime, root: root)
        let artifacts = await environment.artifacts()
        try Task.checkCancellation()
        finish(
          key, id: entry.id, state: .completed, reply: response.text, artifacts: artifacts,
          backend: runtime.identifier, sessionID: response.session,
          instructionsDigest: response.digest)
      } catch {
        guard !Task.isCancelled else { return }
        self?.finish(
          key, id: entry.id,
          state: error is CancellationError ? .interrupted : .failed(error.localizedDescription))
      }
    }
    return true
  }

  private nonisolated static func run(
    _ entry: WritingExchange, in journal: WritingConversation, environment: WritingEnvironment,
    runtime: any AgentRuntime, root: URL
  ) async throws -> (text: String, session: String, digest: String) {
    let history = journal.recoveryContext
    return try await runTurn(
      instructions: environment.instructions, context: environment.contextSummary,
      prompt: "作者本轮委托：\n" + entry.request,
      recovery: history, previousBackend: journal.backend,
      previousDigest: journal.instructionsDigest,
      previousSession: journal.sessionID, tools: environment.tools, runtime: runtime, root: root)
  }

  private nonisolated static func runTurn(
    instructions: String, context: String, prompt: String, recovery: String,
    previousBackend: String?, previousDigest: String?, previousSession: String?,
    tools: AgentToolbox, runtime: any AgentRuntime, root: URL
  ) async throws -> (text: String, session: String, digest: String) {
    let digest = instructionsDigest(instructions)
    let workspace = root.appendingPathComponent("workspace", isDirectory: true)
    let native = root.appendingPathComponent("runtime", isDirectory: true)
    for directory in [workspace, native] {
      guard directory.path == directory.resolvingSymlinksInPath().path else {
        throw CocoaError(.fileWriteNoPermission)
      }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    func invoke(_ session: String, resume: Bool) async throws -> (String, String, String) {
      let history = resume ? "" : recovery
      let input = [
        history.isEmpty ? "" : "以下为旧对话，个人约定以本轮职责说明为准：\n" + history,
        "本轮上下文：\n" + context, prompt,
      ].filter { !$0.isEmpty }.joined(separator: "\n\n")
      let turn = AgentTurn(
        sessionID: session, resume: resume, instructions: instructions, prompt: input,
        storage: native, workspace: workspace)
      return (try await runtime.run(turn, tools: tools), session, digest)
    }
    if previousBackend == runtime.identifier, previousDigest == digest, let previousSession {
      do { return try await invoke(previousSession, resume: true) } catch AgentRuntimeError
        .sessionMissing
      { try Task.checkCancellation() }
    }
    return try await invoke(UUID().uuidString.lowercased(), resume: false)
  }

  private nonisolated static func instructionsDigest(_ instructions: String) -> String {
    Data(SHA256.hash(data: Data(instructions.utf8))).base64EncodedString()
  }

  private func finish(
    _ key: String, id: UUID, state: WritingExchangeState, reply: String? = nil,
    artifacts: [WritingArtifact] = [], backend: String? = nil, sessionID: String? = nil,
    instructionsDigest: String? = nil
  ) {
    guard var value = conversations[key], value.exchanges.last?.id == id,
      value.exchanges.last?.state == .running
    else { return }
    let index = value.exchanges.count - 1
    value.exchanges[index].state = state
    value.exchanges[index].reply = reply
    value.exchanges[index].artifacts = artifacts
    value.instructionsDigest = instructionsDigest
    value.backend = backend
    value.sessionID = sessionID
    requests[key] = nil
    if !stopped, requests.isEmpty, manuscriptRevision == nil { scheduleRevision() }
    do { try write(value, key: key) } catch {
      conversations[key] = value
      pendingSave.insert(key)
      historyError = "未能保存对话：\(error.localizedDescription)"
    }
  }

  func cancelCurrent() { cancel(thread) }
  private func cancel(_ key: String) {
    requests[key]?.cancel()
    if let entry = conversations[key]?.exchanges.last, entry.state == .running {
      finish(key, id: entry.id, state: .interrupted)
    }
  }

  func retry(checkpoint: @escaping @MainActor () async throws -> Void) {
    guard let last = exchanges.last else { return }
    send(last.request, selection: last.selection, retry: true, checkpoint: checkpoint)
  }

  func draftID(_ draft: AgentDraft, reserve: Bool) throws -> UUID? {
    guard var value = conversations[thread],
      let index = value.exchanges.lastIndex(where: { $0.artifacts.contains(.draft(draft)) }),
      let artifact = value.exchanges[index].artifacts.firstIndex(of: .draft(draft))
    else { return nil }
    if let id = value.exchanges[index].savedDrafts[artifact] { return id }
    guard reserve else { return nil }
    let id = UUID()
    value.exchanges[index].savedDrafts[artifact] = id
    try write(value, key: thread)
    return id
  }

  private enum SessionError: LocalizedError {
    case unavailable
    var errorDescription: String? { "Draft 助手当前无法处理请求。" }
  }
}

extension WritingAgentSession {
  func selectModel(_ route: DSHModelRoute?) {
    guard var dsh = runtime as? DSHAgentRuntime, dsh.route != route else { return }
    DSHModelRoute.save(route, in: preferences)
    dsh.route = route
    runtime = dsh
    scheduleRevision()
  }

  func setBackgroundEnabled(_ enabled: Bool) {
    guard enabled != backgroundEnabled else { return }
    preferences.set(enabled, forKey: Self.preference)
    backgroundEnabled = enabled
    scheduleRevision()
  }

  private func scheduleRevision() {
    revisionTask?.cancel()
    revisionTask = nil
    if manuscriptRevision != nil { manuscriptRevision = nil }
    guard !stopped, backgroundEnabled, !isComposing, let source = document,
      source.source == .author,
      source.blocks.contains(where: {
        !$0.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }),
      let profile, let runtime
    else { return }
    revisionTask = Task { [weak self, storage, delay] in
      do {
        try Task.checkCancellation()
        let prior = try storage.loadRevision(articleID: source.id, profileID: profile.id)
        let environment = ManuscriptRevisionEnvironment(profile: profile, article: source)
        if let prior, prior.sourceRevisionID == source.revisionID,
          prior.backend == runtime.identifier,
          prior.instructionsDigest == Self.instructionsDigest(environment.instructions)
        {
          self?.manuscriptRevision = try prior.preview(for: source)
          return
        }
        guard self?.requests.isEmpty == true else { return }
        try await Task.sleep(for: delay)
        try Task.checkCancellation()
        let root = try storage.root(for: profile.id)
          .appendingPathComponent("revision-runtime", isDirectory: true)
        let response = try await Self.runTurn(
          instructions: environment.instructions, context: environment.contextSummary,
          prompt:
            "请从 read_manuscript 的第 0 页读到当前版本末尾，以本轮工具原文为准。用 propose_revision 提交准确的摘要和需要的修改；无须修改时提交空 corrections。",
          recovery: "",
          previousBackend: prior?.backend, previousDigest: prior?.instructionsDigest,
          previousSession: prior?.sessionID, tools: environment.tools, runtime: runtime, root: root)
        let revision = await environment.revision()
        try Task.checkCancellation()
        guard let self, document?.id == source.id, document?.revisionID == source.revisionID,
          !isComposing, let revision
        else { return }
        let record = ManuscriptRevisionRecord(
          id: UUID(), sourceArticleID: source.id, sourceRevisionID: source.revisionID,
          candidateRevisionID: UUID(), proposedAt: Date(), revision: revision,
          backend: runtime.identifier, instructionsDigest: response.digest,
          sessionID: response.session)
        let preview = try record.preview(for: source)
        try storage.saveRevision(record, profileID: profile.id)
        manuscriptRevision = preview
      } catch {
        if !Task.isCancelled {
          Self.logger.error("后台修订未完成：\(error.localizedDescription, privacy: .private)")
        }
      }
    }
  }

  func locate(_ finding: AgentFinding) {
    guard
      exchanges.contains(where: { $0.artifacts.contains(.note(finding)) }),
      let block = document?.blocks.first(where: { $0.id == finding.blockID }),
      block.plainText.range(of: finding.quote, options: .literal) != nil
    else { return }
    locationRequest += 1
    locatedBlockID = finding.blockID
  }
}
