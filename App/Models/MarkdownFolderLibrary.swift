import CryptoKit
import Darwin
import Foundation
import RedraftCore
import UniformTypeIdentifiers

/// Markdown is authoritative. Hidden state is used only while the file and its attachments match.
@MainActor
final class MarkdownFolderLibrary {
  struct Commit {
    let article: LibraryArticle
    let location: URL
    let hasInitialIdeaTitle: Bool
    let hasResolvedIdeaTitle: Bool
    fileprivate let bodyHash: String
    fileprivate let recordHash: String?
    fileprivate let assets: [String: FileStamp?]
    fileprivate let snapshot: Snapshot?
  }

  struct Contents {
    var commits: [Commit] = []
    var folders: [String] = []
    var unreadable: Set<URL> = []
    var notice: String?
  }

  fileprivate struct FileStamp: Equatable {
    var size: Int64
    var inode: UInt64
    var modifiedSeconds: Int
    var modifiedNanoseconds: Int
    var changedSeconds: Int
    var changedNanoseconds: Int

    init(_ value: stat) {
      size = value.st_size
      inode = value.st_ino
      modifiedSeconds = value.st_mtimespec.tv_sec
      modifiedNanoseconds = value.st_mtimespec.tv_nsec
      changedSeconds = value.st_ctimespec.tv_sec
      changedNanoseconds = value.st_ctimespec.tv_nsec
    }
  }

  fileprivate struct Snapshot: Codable {
    struct Attachment: Codable {
      let path: String
      let hash: String
    }

    let bodyHash: String
    let document: Article
    let pending: ReviewBatch?
    let history: UUID?
    let attachments: [UUID: Attachment]
    let hasInitialIdeaTitle: Bool?
    let hasResolvedIdeaTitle: Bool?
  }

  private struct Record: Codable {
    let latest: Snapshot
    // Keeping both revisions lets a reader match the live Markdown even if saving stopped after
    // publishing the record or if replacing the Markdown failed.
    let previous: Snapshot?
  }

  static let ideaFolderName = "灵感"

  let location: URL
  private var ideaFolder: URL {
    location.appendingPathComponent(Self.ideaFolderName, isDirectory: true)
  }
  private let state: URL
  private let fm = FileManager.default
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  init(at folder: URL) throws {
    guard folder.isFileURL else { throw FolderError("请选择本机文件夹。") }
    location = folder.standardizedFileURL.resolvingSymlinksInPath()
    guard try location.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
      throw FolderError("找不到稿件文件夹：\(folder.path)")
    }
    state = location.appendingPathComponent(".redraft", isDirectory: true)
    guard state.resolvingSymlinksInPath().path == state.path else {
      throw FolderError(".redraft 路径无法安全使用。")
    }
    encoder.outputFormatting = [.withoutEscapingSlashes]
  }

  func load(cached: [URL: Commit] = [:]) throws -> Contents {
    var result = Contents()
    var files: [URL] = []
    var folderError: (any Error)?
    let keys: Set<URLResourceKey> = [
      .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .isPackageKey,
    ]
    guard
      let tree = fm.enumerator(
        at: location, includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles, .skipsPackageDescendants],
        errorHandler: { _, error in
          folderError = error
          return false
        })
    else { throw FolderError("无法读取稿件文件夹：\(location.path)") }
    for case let url as URL in tree {
      let values = try url.resourceValues(forKeys: keys)
      if values.isSymbolicLink == true || (values.isDirectory == true && isAssetFolder(url)) {
        tree.skipDescendants()
        continue
      }
      if tree.level == 1, values.isDirectory == true, values.isPackage != true {
        result.folders.append(url.lastPathComponent)
      }
      guard values.isRegularFile == true,
        ["md", "markdown", "mdown"].contains(url.pathExtension.lowercased())
      else { continue }
      files.append(url.standardizedFileURL)
    }
    if let folderError { throw folderError }

    for file in files {
      do { result.commits.append(try load(file, cached: cached[file])) } catch {
        result.unreadable.insert(file)
        if result.notice == nil {
          result.notice = "无法打开「\(file.lastPathComponent)」：\(error.localizedDescription)"
        }
      }
    }
    result.commits.sort {
      if $0.article.document.updatedAt == $1.article.document.updatedAt {
        return $0.location.path < $1.location.path
      }
      return $0.article.document.updatedAt > $1.article.document.updatedAt
    }
    return result
  }

  private func load(_ file: URL, cached: Commit?) throws -> Commit {
    let (bytes, bodyStamp) = try readFile(file)
    guard let markdown = String(data: bytes, encoding: .utf8) else {
      throw FolderError("请将文件保存为 UTF-8 Markdown 后再打开。")
    }
    let bodyHash = Self.digest(bytes)
    let recordBytes = try optionalRead(recordURL(for: file))
    let recordHash = recordBytes.map(Self.digest)
    if let cached, cached.bodyHash == bodyHash, cached.recordHash == recordHash,
      matchesAssets(cached.assets, of: file)
    {
      return cached
    }

    let record = try recordBytes.map { try decoder.decode(Record.self, from: $0) }
    let matching = [record?.latest, record?.previous].compactMap { $0 }.first {
      $0.bodyHash == bodyHash
    }
    let prior = matching ?? record?.latest
    var assets: [String: FileStamp?] = [:]
    if let matching,
      let document = try materialize(matching, beside: file, stamps: &assets)
    {
      return Commit(
        article: LibraryArticle(
          document: document, pending: matching.pending, history: try history(matching)),
        location: file, hasInitialIdeaTitle: matching.hasInitialIdeaTitle == true,
        hasResolvedIdeaTitle: matching.hasResolvedIdeaTitle == true,
        bodyHash: bodyHash, recordHash: recordHash, assets: assets,
        snapshot: matching)
    }

    var assetContents: [String: String] = [:]
    var document = try MarkdownDocumentCodec.decode(
      markdown, fallbackTitle: file.deletingPathExtension().lastPathComponent,
      previous: cached?.article.document ?? prior?.document
    ) { path in
      guard let url = try? attachmentURL(at: path, beside: file) else { return nil }
      assets[path] = .some(try? stamp(url))
      guard let asset = try? attachment(at: path, beside: file) else { return nil }
      assets[path] = asset.stamp
      guard let mime = EditorImages.mime(of: asset.data), mime.hasPrefix("image/") else {
        return nil
      }
      assetContents[path] = Self.digest(asset.data)
      return ImageContent(assetName: path, data: asset.data)
    }
    document.id = prior?.document.id ?? cached?.article.document.id ?? Self.uuid(relativePath(file))
    let attachmentVersion = assetContents.sorted { $0.key < $1.key }
      .map { "\($0.key):\($0.value)" }.joined(separator: "|")
    document.revisionID = Self.uuid("\(document.id.uuidString):\(bodyHash):\(attachmentVersion)")
    document.updatedAt = Date(
      timeIntervalSince1970: Double(bodyStamp.modifiedSeconds) + Double(
        bodyStamp.modifiedNanoseconds) / 1e9)
    document.marks = [:]
    return Commit(
      article: LibraryArticle(document: document, history: try history(prior)),
      location: file, hasInitialIdeaTitle: prior?.hasInitialIdeaTitle == true,
      hasResolvedIdeaTitle: prior?.hasResolvedIdeaTitle == true,
      bodyHash: bodyHash, recordHash: recordHash, assets: assets, snapshot: nil)
  }

  private func draftFolder(_ name: String) throws -> URL {
    let url = location.appendingPathComponent(name, isDirectory: true)
    guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":"),
      !name.contains("\0"), !isAssetFolder(url), url.lastPathComponent == name,
      UTType(filenameExtension: url.pathExtension, conformingTo: .directory)?.conforms(to: .package)
        != true,
      url.resolvingSymlinksInPath().path == url.path
    else { throw FolderError("请换一个文件夹名称，不要使用隐藏目录、附件目录或路径。") }
    return url
  }

  func createFolder(named name: String) throws {
    try locked {
      let url = try draftFolder(name)
      guard try fileType(url) == nil else { throw FolderError("这里已有同名项目，请换一个名称。") }
      try fm.createDirectory(at: url, withIntermediateDirectories: false)
    }
  }

  func save(
    _ article: LibraryArticle, replacing previous: Commit?, resolvesIdeaTitle: Bool = false,
    folderName: String? = nil
  ) throws -> Commit {
    try locked {
      var folder: URL?
      if previous == nil, let folderName {
        folder = try ensureDirectory(draftFolder(folderName))
      }
      return try write(
        article, replacing: previous, in: folder, resolvesIdeaTitle: resolvesIdeaTitle)
    }
  }

  func isInIdeaFolder(_ file: URL) -> Bool { file.path.hasPrefix(ideaFolder.path + "/") }

  func fillInitialIdeaTitle(_ title: String, for previous: Commit) throws {
    try locked {
      var article = previous.article
      let session = try article.makeSession()
      try session.updateDocument { $0.title = title }
      article.document = session.document
      _ = try write(article, replacing: previous, initialIdeaTitle: true)
    }
  }

  func insertDraftIfMissing(_ document: Article, cached: [URL: Commit]) throws -> Commit {
    try locked {
      let contents = try load(cached: cached)
      if let existing = contents.commits.first(where: { $0.article.document.id == document.id }) {
        return existing
      }
      for file in contents.unreadable {
        let associatedID =
          cached[file]?.article.document.id
          ?? (try? optionalRead(recordURL(for: file))
            .map { try decoder.decode(Record.self, from: $0).latest.document.id })
        if associatedID == document.id {
          throw FolderError("无法读取这条灵感对应的稿件，请检查稿件文件后重试。")
        }
      }
      let folder = try ensureDirectory(ideaFolder)
      return try write(
        LibraryArticle(document: document), replacing: nil, in: folder, initialIdeaTitle: true)
    }
  }

  func importLegacy(_ articles: [LibraryArticle], cached: [URL: Commit]) throws -> Int {
    guard !articles.isEmpty else { return 0 }
    return try locked {
      let directory = try ensureDirectory(
        state.appendingPathComponent("migrated", isDirectory: true))
      // A prior process may have stopped between publishing the Markdown and recording the marker.
      let existing = Set(try load(cached: cached).commits.map { $0.article.document.id })
      var imported = 0
      for article in articles {
        let marker = directory.appendingPathComponent(article.document.id.uuidString)
        if try fileType(marker) != nil { continue }
        if !existing.contains(article.document.id) {
          _ = try write(article, replacing: nil)
          imported += 1
        }
        try publish(Data(), to: marker, replacing: false)
      }
      return imported
    }
  }

  func delete(_ commit: Commit) throws {
    try locked {
      try requireUnchanged(commit)
      let trash = state.appendingPathComponent("trash/\(UUID())", isDirectory: true)
      let target = trash.appendingPathComponent(relativePath(commit.location))
      _ = try ensureDirectory(target.deletingLastPathComponent())
      try fm.moveItem(at: commit.location, to: target)
    }
  }

  private func write(
    _ article: LibraryArticle, replacing previous: Commit?, in folder: URL? = nil,
    initialIdeaTitle: Bool = false, resolvesIdeaTitle: Bool = false
  ) throws -> Commit {
    let file =
      try previous?.location ?? availableLocation(for: article.document, in: folder ?? location)
    if let previous { try requireUnchanged(previous) }
    let directory = try ensureDirectory(state.appendingPathComponent("records", isDirectory: true))
    let recordPath = directory.appendingPathComponent(recordURL(for: file).lastPathComponent)
    let existingBytes = try optionalRead(recordPath)
    let existing = try existingBytes.map { try decoder.decode(Record.self, from: $0) }
    var document = article.document
    let prior = previous?.snapshot ?? existing?.latest
    var attachments: [UUID: Snapshot.Attachment] = [:]
    var stamps: [String: FileStamp?] = [:]
    let oldBlocks = Dictionary(
      uniqueKeysWithValues: (previous?.article.document.blocks ?? []).map { ($0.id, $0) })
    for (index, block) in document.blocks.enumerated() {
      guard let image = block.image, let bytes = image.data else { continue }
      let entry: Snapshot.Attachment
      let stamp: FileStamp
      if oldBlocks[block.id]?.image?.data == bytes,
        let saved = prior?.attachments[block.id], let oldStamp = previous?.assets[saved.path] ?? nil
      {
        (entry, stamp) = (saved, oldStamp)
      } else {
        (entry, stamp) = try persistAttachment(image, bytes: bytes, id: block.id, beside: file)
      }
      attachments[block.id] = entry
      stamps[entry.path] = stamp
      var storedImage = image
      storedImage.data = nil
      document.blocks[index].image = storedImage
    }

    // Review decisions and versions can change independently of the public Markdown.
    let sameContent =
      previous.map {
        $0.article.document.title.utf8.elementsEqual(article.document.title.utf8)
          && $0.article.document.blocks == article.document.blocks
      } ?? false
    let existingBody = try previous.map { try readFile($0.location).0 }
    let body: Data
    if sameContent, let existingBody {
      body = existingBody
    } else {
      let markdown = try MarkdownDocumentCodec.encode(article.document) { attachments[$0.id]?.path }
      body = Data(markdown.utf8)
    }
    let bodyHash = Self.digest(body)
    if let previous, previous.snapshot == nil, let existingBody, bodyHash != previous.bodyHash {
      // Preserve the exact original when importing an externally authored file that may contain
      // extensions beyond the editable subset of Markdown.
      let originals = try ensureDirectory(
        state.appendingPathComponent("originals", isDirectory: true))
      let originalKey = recordPath.deletingPathExtension().lastPathComponent
      let target = originals.appendingPathComponent("\(originalKey)-\(previous.bodyHash).md")
      if try fileType(target) == nil { try publish(existingBody, to: target, replacing: false) }
    }

    let historyReference: UUID?
    if article.history == LibraryArticle.History() {
      historyReference = nil
    } else if previous?.article.history == article.history, let known = prior?.history {
      historyReference = known
    } else {
      let id = UUID()
      _ = try ensureDirectory(state.appendingPathComponent("history", isDirectory: true))
      try publish(encoder.encode(article.history), to: historyURL(id), replacing: false)
      historyReference = id
    }
    let snapshot = Snapshot(
      bodyHash: bodyHash, document: document, pending: article.pending,
      history: historyReference, attachments: attachments,
      hasInitialIdeaTitle: initialIdeaTitle ? true : prior?.hasInitialIdeaTitle,
      hasResolvedIdeaTitle: resolvesIdeaTitle ? true : prior?.hasResolvedIdeaTitle)
    let record = Record(latest: snapshot, previous: prior)
    let recordBytes = try encoder.encode(record)
    if let previous { try requireUnchanged(previous) }
    try publish(recordBytes, to: recordPath, replacing: existing != nil)
    do {
      if body != existingBody {
        try publish(body, to: file, replacing: previous != nil) {
          if let previous { try requireUnchanged(previous, checkRecord: false) }
        }
      }
    } catch {
      // A failed body write leaves the matching old record available for the next retry.
      if let existingBytes {
        try? publish(existingBytes, to: recordPath, replacing: true)
      } else {
        try? fm.removeItem(at: recordPath)
      }
      throw error
    }
    // Only remove history generations that neither side of the published record can use.
    let used = Set([historyReference, prior?.history].compactMap { $0 })
    for old in [existing?.latest.history, existing?.previous?.history].compactMap({ $0 })
    where !used.contains(old) {
      try? fm.removeItem(at: historyURL(old))
    }
    return Commit(
      article: article, location: file, hasInitialIdeaTitle: snapshot.hasInitialIdeaTitle == true,
      hasResolvedIdeaTitle: snapshot.hasResolvedIdeaTitle == true,
      bodyHash: bodyHash, recordHash: Self.digest(recordBytes),
      assets: stamps, snapshot: snapshot)
  }

  private func materialize(
    _ snapshot: Snapshot, beside file: URL, stamps: inout [String: FileStamp?]
  ) throws -> Article? {
    var document = snapshot.document
    for (index, block) in document.blocks.enumerated() {
      guard let entry = snapshot.attachments[block.id], var image = block.image else { continue }
      guard let asset = try? attachment(at: entry.path, beside: file),
        Self.digest(asset.data) == entry.hash
      else { return nil }
      stamps[entry.path] = asset.stamp
      image.data = asset.data
      document.blocks[index].image = image
    }
    return document
  }

  private func persistAttachment(
    _ image: ImageContent, bytes: Data, id: UUID, beside file: URL
  ) throws -> (Snapshot.Attachment, FileStamp) {
    let hash = Self.digest(bytes)
    if let path = image.assetName, let existing = try? attachment(at: path, beside: file),
      existing.data == bytes
    {
      return (.init(path: path, hash: hash), existing.stamp)
    }

    let ext =
      EditorImages.mime(of: bytes).flatMap { UTType(mimeType: $0)?.preferredFilenameExtension }
      ?? "bin"
    let path = "assets/redraft/\(id.uuidString.lowercased())-\(hash).\(ext)"
    let url = try attachmentURL(at: path, beside: file)
    _ = try ensureDirectory(url.deletingLastPathComponent())
    if let old = try optionalRead(url) {
      guard old == bytes else { throw FolderError("已有同名附件，请检查稿件旁的 assets 文件夹。") }
    } else {
      try publish(bytes, to: url, replacing: false)
    }
    return (.init(path: path, hash: hash), try stamp(url))
  }

  private func availableLocation(for article: Article, in folder: URL) throws -> URL {
    let seed = article.title.trimmingCharacters(in: .whitespacesAndNewlines)
    let first = article.blocks.lazy.flatMap { $0.plainText.split(whereSeparator: \.isNewline) }
      .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    let cleaned = (seed.isEmpty ? first ?? "未命名文章" : seed)
      .components(separatedBy: CharacterSet(charactersIn: "/:").union(.controlCharacters))
      .joined(separator: "-").trimmingCharacters(
        in: .whitespacesAndNewlines.union(.init(charactersIn: ".")))
    var name = ""
    for character in cleaned.prefix(40) {
      if name.utf8.count + String(character).utf8.count > 160 { break }
      name.append(character)
    }
    if name.isEmpty { name = "未命名文章" }
    var url = folder.appendingPathComponent(name).appendingPathExtension("md")
    var suffix = 1
    while try fileType(url) != nil || fileType(recordURL(for: url)) != nil {
      suffix += 1
      url = folder.appendingPathComponent("\(name) \(suffix)").appendingPathExtension("md")
    }
    return url
  }

  private func requireUnchanged(_ previous: Commit, checkRecord: Bool = true) throws {
    guard let disk = try optionalRead(previous.location), Self.digest(disk) == previous.bodyHash,
      matchesAssets(previous.assets, of: previous.location)
    else { throw FolderError.conflict }
    if checkRecord {
      let metadata = try optionalRead(recordURL(for: previous.location))
      guard metadata.map(Self.digest) == previous.recordHash else { throw FolderError.conflict }
    }
  }

  private func history(_ snapshot: Snapshot?) throws -> LibraryArticle.History {
    guard let id = snapshot?.history else { return .init() }
    return try decoder.decode(LibraryArticle.History.self, from: readFile(historyURL(id)).0)
  }

  private func recordURL(for file: URL) -> URL {
    state.appendingPathComponent("records/\(Self.digest(Data(relativePath(file).utf8))).json")
  }

  private func historyURL(_ id: UUID) -> URL {
    state.appendingPathComponent("history/\(id.uuidString).json")
  }

  private func relativePath(_ file: URL) -> String {
    String(file.path.dropFirst(location.path.count + (location.path == "/" ? 0 : 1)))
  }

  private func isAssetFolder(_ url: URL) -> Bool {
    ["assets", "attachments"].contains(url.lastPathComponent.lowercased())
  }

  private func contains(_ url: URL) -> Bool {
    url.path.hasPrefix(location.path == "/" ? "/" : location.path + "/")
      && url.path != location.path
  }

  private func attachmentURL(at path: String, beside file: URL) throws -> URL {
    guard let decoded = path.removingPercentEncoding, !decoded.hasPrefix("/"),
      !decoded.contains(":"), !decoded.contains("\0"), !decoded.isEmpty
    else { throw FolderError.invalidAttachment }
    let url = file.deletingLastPathComponent().appendingPathComponent(decoded).standardizedFileURL
      .resolvingSymlinksInPath()
    guard contains(url), !url.path.hasPrefix(state.path + "/") else {
      throw FolderError.invalidAttachment
    }
    return url
  }

  private func attachment(at path: String, beside file: URL) throws -> (
    data: Data, stamp: FileStamp
  ) {
    let url = try attachmentURL(at: path, beside: file)
    let current = try stamp(url)
    guard current.size > 0, current.size <= 12 * 1024 * 1024 else {
      throw FolderError.invalidAttachment
    }
    return try readFile(url)
  }

  private func matchesAssets(_ assets: [String: FileStamp?], of file: URL) -> Bool {
    assets.allSatisfy { path, old in
      let next = try? stamp(attachmentURL(at: path, beside: file))
      return next == old
    }
  }

  private func stamp(_ url: URL) throws -> FileStamp {
    var value = stat()
    guard lstat(url.path, &value) == 0 else { throw posixError() }
    guard mode_t(value.st_mode) & S_IFMT == S_IFREG else { throw FolderError("不是可读取的稿件文件。") }
    return FileStamp(value)
  }

  private func fileType(_ url: URL) throws -> mode_t? {
    var value = stat()
    if lstat(url.path, &value) == 0 { return value.st_mode & S_IFMT }
    if errno == ENOENT { return nil }
    throw posixError()
  }

  private func readFile(_ file: URL) throws -> (Data, FileStamp) {
    let before = try stamp(file)
    let data = try Data(contentsOf: file)
    guard try stamp(file) == before else { throw FolderError.conflict }
    return (data, before)
  }

  private func optionalRead(_ url: URL) throws -> Data? {
    guard try fileType(url) != nil else { return nil }
    return try readFile(url).0
  }

  private func ensureDirectory(_ url: URL) throws -> URL {
    guard contains(url), url.resolvingSymlinksInPath().path == url.path else {
      throw FolderError("存储目录无法安全使用：\(url.path)")
    }
    try fm.createDirectory(at: url, withIntermediateDirectories: true)
    guard try fileType(url) == S_IFDIR, url.resolvingSymlinksInPath().path == url.path else {
      throw FolderError("存储目录无法安全使用：\(url.path)")
    }
    return url
  }

  private func locked<T>(_ body: () throws -> T) throws -> T {
    let dir = try ensureDirectory(state)
    let lock = dir.appendingPathComponent("write.lock")
    let handle = open(lock.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard handle >= 0 else { throw posixError() }
    defer { close(handle) }
    guard flock(handle, LOCK_EX | LOCK_NB) == 0 else {
      throw FolderError("稿件文件夹正在由另一个 Redraft 窗口写入，请重试。")
    }
    return try body()
  }

  private func publish(
    _ data: Data, to url: URL, replacing: Bool, beforeRename: () throws -> Void = {}
  ) throws {
    let parent = url.deletingLastPathComponent()
    guard parent.resolvingSymlinksInPath().path == parent.path else { throw FolderError.conflict }
    let directory = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard directory >= 0 else { throw posixError() }
    defer { close(directory) }
    var original = stat()
    guard fstat(directory, &original) == 0 else { throw posixError() }
    let name = url.lastPathComponent
    let part = ".redraft-\(UUID()).tmp"
    // Resolve staging and rename against the same directory so replacing a folder with a
    // symlink cannot redirect an in-progress write.
    let staged = openat(directory, part, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(0o666))
    guard staged >= 0 else { throw posixError() }
    defer { unlinkat(directory, part, 0) }
    let handle = FileHandle(fileDescriptor: staged, closeOnDealloc: true)
    defer { try? handle.close() }
    if replacing {
      var existing = stat()
      guard fstatat(directory, name, &existing, AT_SYMLINK_NOFOLLOW) == 0 else {
        throw posixError()
      }
      guard existing.st_mode & S_IFMT == S_IFREG else { throw FolderError.conflict }
      guard fchmod(staged, existing.st_mode & 0o7777) == 0 else { throw posixError() }
    }
    try handle.write(contentsOf: data)
    try handle.synchronize()
    try beforeRename()
    var current = stat()
    guard parent.resolvingSymlinksInPath().path == parent.path, lstat(parent.path, &current) == 0,
      original.st_dev == current.st_dev, original.st_ino == current.st_ino
    else { throw FolderError.conflict }
    let result =
      replacing
      ? renameat(directory, part, directory, name)
      : renameatx_np(directory, part, directory, name, UInt32(RENAME_EXCL))
    guard result == 0 else { throw posixError() }
  }

  private func posixError() -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }

  private static func digest(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }

  private static func uuid(_ value: String) -> UUID {
    let bytes = Array(SHA256.hash(data: Data(value.utf8)).prefix(16))
    return UUID(
      uuid: (
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], 0x80 | bytes[6] & 0x0F,
        bytes[7], 0x80 | bytes[8] & 0x3F, bytes[9], bytes[10], bytes[11], bytes[12], bytes[13],
        bytes[14], bytes[15]
      ))
  }
}

private struct FolderError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
  static let invalidAttachment = Self("图片附件不存在、超出限制或在稿件目录之外。")
  static let conflict = Self("稿件或附件已在磁盘上改动。Redraft 已保留外部文件及当前未保存的编辑。")
}
