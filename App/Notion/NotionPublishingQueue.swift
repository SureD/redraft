import Combine
import Darwin
import Foundation
import RedraftCore

enum NotionPublicationStatus: Equatable {
  case queued, sending
  case waiting(String)
  case needsAttention(String)
  case published(URL)
}

/// A submitted revision is immutable. Each remote write records its intent before sending,
/// so a restart cannot accidentally repeat a request that may have succeeded in Notion.
@MainActor
final class NotionPublishingQueue: ObservableObject {
  private struct PersistenceFailure: LocalizedError {
    var errorDescription: String? { NotionFailure.unusableQueue.localizedDescription }
  }

  private struct Step: Codable {
    let parent: UUID
    let path: [Int]
    var offset: Int
  }

  private enum Phase: Codable {
    case ready, writing
    case waiting(Date, String, canRetryNow: Bool)
    case blocked(String)
    case uncertain(String)
    case published
  }

  private struct Job: Identifiable, Codable {
    let id: UUID
    let articleID: UUID
    let revision: UUID
    let destination: UUID
    let title: String
    var page: NotionDestination?
    var steps: [Step] = []
    var phase: Phase = .ready
    var attempts = 0

    var unconfirmed: NotionFailure { page == nil ? .unconfirmedPage : .unconfirmedContent }

    var runAfter: Date? {
      switch phase {
      case .ready: .distantPast
      case .waiting(let date, _, _): date
      default: nil
      }
    }
  }

  private struct State: Codable {
    var destination: NotionDestination?
    var jobs: [Job] = []
    var pauseUntil: Date?
  }

  @Published private var state: State
  @Published private var activeID: UUID?
  @Published private(set) var queueNotice: String?
  var destination: NotionDestination? { state.destination }

  private let files: QueueFiles
  private let credentials: any NotionCredentialStoring
  private let client: NotionClient
  private var running = false
  private var worker: Task<Void, Never>?
  private var scheduledAt: Date?
  private var scheduledJob: UUID?
  private var generation = UUID()
  private var configuring = false

  init(
    folder: URL, transport: any NotionTransport = NotionHTTPS(),
    credentials: any NotionCredentialStoring = NotionKeychain()
  ) throws {
    let files = try QueueFiles(folder: folder)
    self.files = files
    self.credentials = credentials
    client = NotionClient(transport: transport)
    state = try files.readState()
  }

  func start() {
    running = true
    kick()
  }

  func stop() {
    running = false
    worker?.cancel()
  }

  func configure(parent: String, token: String?) async throws {
    guard !configuring else { return }
    guard let id = NotionDestination.id(from: parent) else { throw NotionFailure.invalidPage }
    let supplied = token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard let effective = try supplied.isEmpty ? credentials.token(for: id) : supplied,
      !effective.isEmpty
    else { throw NotionFailure.missingCredential }
    guard effective.utf8.count <= 512,
      effective.unicodeScalars.allSatisfy({ (33...126).contains($0.value) })
    else { throw NotionFailure.invalidCredential }
    configuring = true
    defer { configuring = false }
    let page = try await client.page(id, token: effective)
    try credentials.save(effective, for: id)
    try persist { $0.destination = page.destination }
    retryPending()
  }

  func enqueue(_ article: Article, title: String? = nil) throws {
    if status(for: article) != nil { return }
    guard queueNotice == nil else { throw NotionFailure.unusableQueue }
    guard let destination else { throw NotionFailure.missingCredential }
    let candidate = (title ?? article.title).trimmingCharacters(in: .whitespacesAndNewlines)
    let firstLine = article.blocks.lazy.flatMap { $0.plainText.split(whereSeparator: \.isNewline) }
      .first.map(String.init)
    let name = candidate.isEmpty ? String((firstLine ?? "未命名文章").prefix(120)) : candidate
    let job = Job(
      id: UUID(), articleID: article.id, revision: article.revisionID,
      destination: destination.pageID, title: name)
    // Validate the local attachment and block structure before creating an outgoing job.
    _ = try NotionArticleContent(article: article, title: name)
    var outgoing = article
    outgoing.marks = [:]
    try files.writeSnapshot(outgoing, id: job.id)
    try persist { $0.jobs.append(job) }
    kick()
  }

  func status(for article: Article) -> NotionPublicationStatus? {
    guard let job = job(for: article) else { return nil }
    switch job.phase {
    case .published:
      return job.page.map { .published($0.pageURL) }
    case .uncertain(let message), .blocked(let message):
      return .needsAttention(message)
    case .writing where activeID != job.id:
      return .needsAttention(job.unconfirmed.localizedDescription)
    default:
      break
    }
    guard destination?.pageID == job.destination else {
      return .waiting("这篇稿件仍等待原选定的 Notion 页面。重新连接该页面即可继续发送。")
    }
    if activeID == job.id { return .sending }
    switch job.phase {
    case .waiting(_, let message, _): return .waiting(message)
    default: return .queued
    }
  }

  func inspectionURL(for article: Article) -> URL? {
    guard let job = job(for: article) else { return nil }
    return job.page?.pageURL ?? NotionDestination.fallbackURL(for: job.destination)
  }

  private func job(for article: Article) -> Job? {
    state.jobs.first { $0.articleID == article.id && $0.revision == article.revisionID }
  }

  func retryPending() {
    do {
      if queueNotice != nil {
        guard activeID == nil else { return }
        state = try files.readState()
      }
      try persist { state in
        for index in state.jobs.indices
        where state.jobs[index].destination == state.destination?.pageID {
          switch state.jobs[index].phase {
          case .blocked, .waiting(_, _, canRetryNow: true):
            state.jobs[index].phase = .ready
            state.jobs[index].attempts = 0
          default: break
          }
        }
      }
      queueNotice = nil
      kick()
    } catch { queueNotice = NotionFailure.unusableQueue.localizedDescription }
  }

  private func persist(_ change: (inout State) -> Void) throws {
    var next = state
    change(&next)
    do { try files.writeState(next) } catch {
      queueNotice = NotionFailure.unusableQueue.localizedDescription
      throw PersistenceFailure()
    }
    state = next
  }

  private func record(_ job: Job) throws {
    try persist { state in
      if let index = state.jobs.firstIndex(where: { $0.id == job.id }) { state.jobs[index] = job }
      if case .waiting(let date, _, canRetryNow: false) = job.phase {
        state.pauseUntil = max(state.pauseUntil ?? .distantPast, date)
      }
    }
  }

  private func kick() {
    guard running, queueNotice == nil, activeID == nil,
      let pageID = state.destination?.pageID
    else { return }
    let candidates = state.jobs.compactMap { job -> (job: Job, date: Date)? in
      guard job.destination == pageID, let date = job.runAfter else { return nil }
      return (job, max(date, state.pauseUntil ?? .distantPast))
    }
    guard let next = candidates.min(by: { $0.date < $1.date }) else {
      worker?.cancel()
      return
    }
    if worker?.isCancelled == false, scheduledJob == next.job.id, scheduledAt == next.date {
      return
    }
    worker?.cancel()
    let ticket = UUID()
    generation = ticket
    scheduledAt = next.date
    scheduledJob = next.job.id
    worker = Task { [weak self] in
      let wait = next.date.timeIntervalSinceNow
      if wait > 0 {
        try? await Task.sleep(for: .seconds(min(wait, 60)))
      }
      guard let self, generation == ticket else { return }
      defer {
        worker = nil
        scheduledAt = nil
        scheduledJob = nil
        kick()
      }
      guard !Task.isCancelled, running, state.destination?.pageID == pageID, next.date <= Date()
      else {
        return
      }
      await process(next.job)
    }
  }

  private func process(_ original: Job) async {
    var job = original
    activeID = original.id
    defer { activeID = nil }
    do {
      guard let token = try credentials.token(for: job.destination) else {
        throw NotionFailure.missingCredential
      }
      let article = try files.readSnapshot(job.id)
      guard article.id == job.articleID, article.revisionID == job.revision else {
        throw NotionFailure.unusableQueue
      }
      let content = try NotionArticleContent(article: article, title: job.title)
      let imageSizes = content.attachmentSizes
      if !imageSizes.isEmpty, let limit = try await client.fileSizeLimit(token: token),
        imageSizes.contains(where: { $0 > limit })
      {
        throw NotionFailure.imageLimit
      }

      var firstBatchUploads: [UUID: UUID]?
      if job.page == nil {
        let roots = try content.children(at: [])
        let batch = try content.batch(at: [], offset: 0)
        let complete =
          batch.count == roots.count
          && batch.allSatisfy { $0.children.count == $0.firstUnsentChild }
        let initial = complete ? batch : []
        let uploads = try await upload(batch, job: job, token: token)
        let body = try content.createBody(parent: job.destination, roots: initial, uploads: uploads)
        try requireDestination(job)
        job.phase = .writing
        try record(job)
        let page = try await client.createPage(parent: job.destination, token: token, body: body)
        job.page = page.destination
        job.steps = complete ? [] : [.init(parent: page.id, path: [], offset: 0)]
        job.phase = complete ? .published : .ready
        job.attempts = 0
        try record(job)
        firstBatchUploads = complete ? nil : uploads
      }

      while let step = job.steps.last {
        let batch = try content.batch(at: step.path, offset: step.offset)
        guard !batch.isEmpty else { throw NotionFailure.unusableQueue }
        let uploads: [UUID: UUID]
        if let firstBatchUploads, step.path.isEmpty, step.offset == 0 {
          uploads = firstBatchUploads
        } else {
          uploads = try await upload(batch, job: job, token: token)
        }
        let body = try content.appendBody(batch, uploads: uploads)
        try requireDestination(job)
        job.phase = .writing
        try record(job)
        let ids = try await client.append(
          to: step.parent, token: token, body: body, count: batch.count)
        let nextOffset = step.offset + batch.count
        job.steps.removeLast()
        if nextOffset < (try content.children(at: step.path)).count {
          job.steps.append(.init(parent: step.parent, path: step.path, offset: nextOffset))
        }
        for index in batch.indices.reversed()
        where batch[index].children.count > batch[index].firstUnsentChild {
          job.steps.append(
            .init(
              parent: ids[index], path: step.path + [step.offset + index],
              offset: batch[index].firstUnsentChild))
        }
        job.phase = job.steps.isEmpty ? .published : .ready
        job.attempts = 0
        try record(job)
      }
      if case .published = job.phase { files.removeSnapshot(job.id) }
    } catch let failure as NotionFailure {
      if case .unknownWrite = failure, case .writing = job.phase {
        job.phase = .uncertain(job.unconfirmed.localizedDescription)
      } else if let delay = failure.retryDelay {
        let offline: Bool = if case .offline = failure { true } else { false }
        let hasServerDelay: Bool = if case .temporary(.some) = failure { true } else { false }
        job.attempts = min(job.attempts + 1, 10)
        if offline || job.attempts < 8 {
          let backoff = min(pow(2, Double(job.attempts)), 120)
          job.phase = .waiting(
            Date().addingTimeInterval(max(delay, backoff)), failure.localizedDescription,
            canRetryNow: !hasServerDelay)
        } else {
          job.phase = .blocked("Notion 多次未能处理这篇稿件，可以稍后重试。")
        }
      } else {
        job.phase = .blocked(failure.localizedDescription)
      }
      report(job)
    } catch is CancellationError {
      // At this point transport has either not started or already returned a known result.
      job.phase = .ready
      report(job)
    } catch {
      queueNotice = NotionFailure.unusableQueue.localizedDescription
    }
  }

  private func requireDestination(_ job: Job) throws {
    try Task.checkCancellation()
    guard destination?.pageID == job.destination else { throw CancellationError() }
  }

  private func upload(_ batch: [NotionArticleContent.Node], job: Job, token: String) async throws
    -> [UUID: UUID]
  {
    var uploads: [UUID: UUID] = [:]
    for attachment in batch.compactMap(\.attachment) {
      try requireDestination(job)
      uploads[attachment.id] = try await client.upload(attachment, token: token)
    }
    return uploads
  }

  private func report(_ job: Job) {
    do { try record(job) } catch { queueNotice = NotionFailure.unusableQueue.localizedDescription }
  }

  private final class QueueFiles {
    private let folder: URL
    private let descriptor: Int32

    init(folder: URL) throws {
      let base = folder.appendingPathComponent(".redraft", isDirectory: true)
      let queue = base.appendingPathComponent("notion", isDirectory: true)
      for path in [base, queue] {
        do {
          try FileManager.default.createDirectory(
            at: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch let error as CocoaError where error.code == .fileWriteFileExists {}
        let properties = try path.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard properties.isDirectory == true, properties.isSymbolicLink != true else {
          throw NotionFailure.unusableQueue
        }
      }
      let fd = open(
        queue.appendingPathComponent("queue.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC,
        S_IRUSR | S_IWUSR)
      guard fd >= 0 else { throw NotionFailure.unusableQueue }
      guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
        close(fd)
        throw NotionFailure.queueLocked
      }
      descriptor = fd
      self.folder = queue
    }

    deinit { close(descriptor) }

    func readState() throws -> State {
      let url = folder.appendingPathComponent("queue.json")
      if !FileManager.default.fileExists(atPath: url.path) { return State() }
      var state = try JSONDecoder().decode(State.self, from: Data(contentsOf: url))
      for index in state.jobs.indices {
        if case .writing = state.jobs[index].phase {
          let failure = state.jobs[index].unconfirmed
          state.jobs[index].phase = .uncertain(failure.localizedDescription)
        }
      }
      return state
    }

    func writeState(_ state: State) throws {
      try write(JSONEncoder().encode(state), to: folder.appendingPathComponent("queue.json"))
    }

    func readSnapshot(_ id: UUID) throws -> Article {
      try JSONDecoder().decode(Article.self, from: Data(contentsOf: snapshotURL(id)))
    }

    func writeSnapshot(_ article: Article, id: UUID) throws {
      try write(JSONEncoder().encode(article), to: snapshotURL(id))
    }

    func removeSnapshot(_ id: UUID) { try? FileManager.default.removeItem(at: snapshotURL(id)) }

    private func snapshotURL(_ id: UUID) -> URL {
      folder.appendingPathComponent(id.uuidString.lowercased() + ".article.json")
    }

    private func write(_ data: Data, to url: URL) throws {
      try data.write(to: url, options: .atomic)
      let file = try FileHandle(forUpdating: url)
      defer { try? file.close() }
      try file.synchronize()
      let directory = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard directory >= 0 else { throw NotionFailure.unusableQueue }
      defer { close(directory) }
      guard fsync(directory) == 0 else { throw NotionFailure.unusableQueue }
    }
  }
}
