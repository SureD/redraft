import Foundation

@main
@MainActor
struct IdeaStoreTests {
  static func main() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    try captureAndResume(root.appendingPathComponent("history/state.json"))
    try failedWrites(root.appendingPathComponent("writable/state.json"))
    try failedLoad(root.appendingPathComponent("corrupt.json"))
    try existingHistorySurvivesAnOverlappingInstance(root.appendingPathComponent("shared.json"))
    try legacyRecovery(root.appendingPathComponent("legacy.json"))
    try captureWithPendingLinks(root.appendingPathComponent("pending.json"))
    try durableLink(root.appendingPathComponent("linked.json"))
    try failedLinkWrites(root.appendingPathComponent("link-failure/state.json"))
    print("Idea store: 8 scenarios passed")
  }

  private static func captureAndResume(_ url: URL) throws {
    let empty = IdeaStore(fileURL: url)
    try require(empty.issue == nil && empty.entries.isEmpty && !empty.canSave, "Start blank")
    empty.updateDraft(" \n\t ")
    empty.save()
    try require(empty.entries.isEmpty, "Whitespace-only input must not create an idea")

    let firstText = "  云层的下面\n\n🌤️ 还有一行\n"
    empty.updateDraft(firstText)
    let store = IdeaStore(fileURL: url)
    try require(store.entries.isEmpty && store.draftText == firstText, "Restore unsubmitted draft")
    store.save()
    guard let first = store.entries.first else { throw Failure("First idea was not saved") }
    try require(
      first.text == firstText && store.draftText.isEmpty, "Save exact text and clear draft")

    for text in ["第二条", "第三条"] {
      store.updateDraft(text)
      store.save()
    }
    try require(store.entries.map(\.text) == ["第三条", "第二条", firstText], "Keep all ideas in order")

    store.updateDraft("下次继续写")
    let restored = IdeaStore(fileURL: url)
    try require(
      restored.entries == store.entries && restored.draftText == "下次继续写",
      "Restore the new draft separately from saved originals")
    restored.save()
    try require(
      restored.entries.first?.text == "下次继续写"
        && Array(restored.entries.dropFirst()) == store.entries,
      "Saving adds a new idea without changing any saved originals")
  }

  private static func failedWrites(_ url: URL) throws {
    let store = IdeaStore(fileURL: url)
    store.updateDraft("要保留的草稿")
    let directory = url.deletingLastPathComponent()
    let library = directory.appendingPathComponent("library", isDirectory: true)
    let backup = directory.appendingPathExtension("backup")
    try FileManager.default.moveItem(at: directory, to: backup)
    try Data().write(to: directory)
    store.updateDraft("更完整的草稿")
    try require(
      store.issue == .draftWrite && store.hasUnpersistedChanges && store.draftText == "更完整的草稿",
      "A failed draft checkpoint retains the latest text and reports the failure")
    let saved = store.save(to: library)
    try require(
      saved == nil && store.issue == .save && store.entries.isEmpty && store.draftText == "更完整的草稿",
      "A failed capture must not add a history item, return a reservation, or clear draft text")

    try FileManager.default.removeItem(at: directory)
    try FileManager.default.moveItem(at: backup, to: directory)
    try require(IdeaStore(fileURL: url).draftText == "要保留的草稿", "Keep the last durable snapshot")
    store.retry()
    try require(
      store.issue == nil && !store.hasUnpersistedChanges && store.draftText.isEmpty,
      "Retry publishes the entry and clears the draft only after write succeeds")
    let reopened = IdeaStore(fileURL: url)
    try require(
      reopened.entries.map(\.text) == ["更完整的草稿"] && reopened.draftText.isEmpty
        && reopened.entries.first?.draftLink
          == IdeaDraftLink(folder: library.standardizedFileURL, hasCreatedDraft: false),
      "Retry saves exactly one original and its pending link in the original folder")
  }

  private static func failedLoad(_ url: URL) throws {
    let seed = IdeaStore(fileURL: url)
    seed.updateDraft("可恢复的想法")
    seed.save()
    let backup = try Data(contentsOf: url)
    let unreadable = Data("{断掉的文件".utf8)
    try unreadable.write(to: url, options: .atomic)

    let store = IdeaStore(fileURL: url)
    try require(store.issue == .load && !store.canSave, "Report unavailable instead of empty")
    store.updateDraft("不应该覆盖")
    store.save()
    try require(try Data(contentsOf: url) == unreadable, "Do not replace unreadable history")
    try backup.write(to: url, options: .atomic)
    store.retry()
    try require(
      store.issue == nil && store.entries == seed.entries, "Retry reads recovered history")
  }

  private static func existingHistorySurvivesAnOverlappingInstance(_ url: URL) throws {
    let first = IdeaStore(fileURL: url)
    let second = IdeaStore(fileURL: url)
    first.updateDraft("第一个实例")
    first.save()
    second.updateDraft("第二个实例")
    second.save()
    try require(second.issue == .save && second.draftText == "第二个实例", "Keep competing draft")
    try require(
      IdeaStore(fileURL: url).entries == first.entries, "Preserve previously written history")
  }

  private static func legacyRecovery(_ url: URL) throws {
    let originals = ["第一条\n正文", "第二条", "第三条", "第四条"].map { LegacyEntry(text: $0) }
    let newDraft = " 保留新草稿\n"
    let initial = LegacyState(entries: originals, newDraft: newDraft)
    try JSONEncoder().encode(initial).write(to: url)
    try require(IdeaStore(fileURL: url).draftText == newDraft, "Preserve an unchanged v1 composer")

    var legacy = initial
    legacy.edits = [
      originals[0].id: "第一条未保存编辑 ",
      originals[1].id: "  最后选中的编辑",
      originals[2].id: "第一条未保存编辑 ",
      originals[3].id: " \n",
    ]
    legacy.selectedEntryID = originals[1].id
    try JSONEncoder().encode(legacy).write(to: url)
    let store = IdeaStore(fileURL: url)
    let recovered = newDraft + "\n\n  最后选中的编辑\n\n第一条未保存编辑 "
    try require(store.issue == nil && store.draftText == recovered, "Recover distinct v1 edits")
    try require(IdeaStore(fileURL: url).draftText == recovered, "Read-only migration is repeatable")
    try require(
      store.entries.map(\.id) == originals.map(\.id)
        && store.entries.map(\.text) == originals.map(\.text)
        && store.entries.map(\.createdAt) == originals.map(\.createdAt)
        && store.entries.map(\.updatedAt) == originals.map(\.updatedAt)
        && store.entries.allSatisfy { $0.draftLink == nil },
      "Retain every original, including identities, dates and text")
    let library = url.deletingLastPathComponent().appendingPathComponent(
      "library", isDirectory: true)
    try require(
      store.pendingDrafts(in: library).map(\.id) == Array(originals.reversed().map(\.id)),
      "Version 1 originals are pending, oldest first")
    store.updateDraft(recovered + "\n新的一句")
    let restored = IdeaStore(fileURL: url)
    try require(
      restored.draftText == recovered + "\n新的一句" && restored.entries == store.entries,
      "Write the new format without appending the legacy edits again")
  }

  private static func captureWithPendingLinks(_ url: URL) throws {
    let store = IdeaStore(fileURL: url)
    let root = url.deletingLastPathComponent()
    let firstFolder = root.appendingPathComponent("./first", isDirectory: true)
    let secondFolder = root.appendingPathComponent("second", isDirectory: true)
    let unlinked = try capture("没有文件夹时写下的想法", in: nil, store: store)
    let first = try capture("第一处的待同步想法", in: firstFolder, store: store)
    let second = try capture("第二处的待同步想法", in: secondFolder, store: store)
    let complete = try capture("已同步的想法", in: firstFolder, store: store)
    try store.markDraftCreated(for: complete.id)
    store.syncIssue = .write

    let reopened = IdeaStore(fileURL: url)
    try require(
      reopened.entries.dropFirst().elementsEqual([second, first, unlinked])
        && first.draftLink
          == IdeaDraftLink(folder: firstFolder.standardizedFileURL, hasCreatedDraft: false)
        && unlinked.draftLink == nil && reopened.draftText.isEmpty && reopened.syncIssue == nil,
      "Atomically commit each original and reservation, keeping sync errors in memory")
    try require(
      reopened.pendingDrafts(in: firstFolder).map(\.id) == [unlinked.id, first.id]
        && reopened.pendingDrafts(in: secondFolder).map(\.id) == [unlinked.id, second.id],
      "List unlinked and matching pending ideas oldest first, excluding completed links")

    _ = try reopened.reserveDraft(for: unlinked.id, in: firstFolder)
    try reopened.markDraftCreated(for: first.id)
    let resumed = IdeaStore(fileURL: url)
    try require(
      resumed.pendingDrafts(in: firstFolder).map(\.id) == [unlinked.id]
        && resumed.pendingDrafts(in: secondFolder).map(\.id) == [second.id],
      "After retry, only pending ideas for the selected folder remain eligible")
  }

  private static func capture(_ text: String, in folder: URL?, store: IdeaStore) throws -> IdeaEntry
  {
    store.updateDraft(text)
    guard let idea = store.save(to: folder), idea.text == text else {
      throw Failure("Capture did not return the saved original")
    }
    return idea
  }

  private static func durableLink(_ url: URL) throws {
    let store = IdeaStore(fileURL: url)
    store.updateDraft("  原始想法\n内容 👩🏽‍💻")
    store.save()
    guard let original = store.entries.first else { throw Failure("Original idea not available") }
    let competing = IdeaStore(fileURL: url)
    let folder = url.deletingLastPathComponent().appendingPathComponent(
      "./library", isDirectory: true)
    let alternative = folder.appendingPathExtension("other")

    try expectFailure("Do not mark a draft without a durable reservation") {
      try store.markDraftCreated(for: original.id)
    }
    try expectFailure("A remote URL is not a local manuscript folder") {
      _ = try store.reserveDraft(for: original.id, in: URL(string: "https://example.com/")!)
    }
    let reserved = try store.reserveDraft(for: original.id, in: folder)
    try require(
      reserved.folder == folder.standardizedFileURL && !reserved.hasCreatedDraft, "Reserve folder")
    try expectFailure("A stale instance may not reserve the same idea in another folder") {
      _ = try competing.reserveDraft(for: original.id, in: alternative)
    }

    let reopened = IdeaStore(fileURL: url)
    try require(
      try reopened.reserveDraft(for: original.id, in: alternative) == reserved,
      "Restore one pending reservation in the original folder")
    try reopened.markDraftCreated(for: original.id)
    try reopened.markDraftCreated(for: original.id)

    let complete = IdeaStore(fileURL: url)
    let link = try complete.reserveDraft(for: original.id, in: alternative)
    try require(
      link.folder == reserved.folder && link.hasCreatedDraft, "Complete one durable association")
    try require(
      complete.entries.count == 1 && complete.entries.first?.text == original.text
        && complete.entries.first?.createdAt == original.createdAt
        && complete.entries.first?.updatedAt == original.updatedAt && complete.draftText.isEmpty,
      "Linking a draft leaves the written original and its dates intact")
  }

  private static func failedLinkWrites(_ url: URL) throws {
    let store = IdeaStore(fileURL: url)
    store.updateDraft("保留原始想法")
    store.save()
    guard let original = store.entries.first else { throw Failure("Original idea not available") }
    let folder = url.deletingLastPathComponent().appendingPathComponent(
      "library", isDirectory: true)
    let lastGoodState = try Data(contentsOf: url)
    let corrupt = Data("写入冲突".utf8)

    try corrupt.write(to: url, options: .atomic)
    try expectFailure("Reservation write must fail if the stored version changed") {
      _ = try store.reserveDraft(for: original.id, in: folder)
    }
    try require(
      store.entries == [original], "Do not expose a reservation that could not be written")
    try lastGoodState.write(to: url, options: .atomic)
    let reservation = try store.reserveDraft(for: original.id, in: folder)

    let pendingState = try Data(contentsOf: url)
    try corrupt.write(to: url, options: .atomic)
    try expectFailure("Completion write must fail if the stored version changed") {
      try store.markDraftCreated(for: original.id)
    }
    try require(store.entries.first?.draftLink == reservation, "Retain the pending reservation")
    try pendingState.write(to: url, options: .atomic)
    try store.markDraftCreated(for: original.id)
    let restored = IdeaStore(fileURL: url)
    try require(
      restored.entries.first?.draftLink?.hasCreatedDraft == true, "Retry completes association")
  }

  private struct LegacyState: Encodable {
    let version = 1
    let entries: [LegacyEntry]
    let newDraft: String
    var edits: [UUID: String] = [:]
    var selectedEntryID: UUID?
  }

  private struct LegacyEntry: Encodable {
    let id = UUID()
    let text: String
    let createdAt = Date(timeIntervalSinceReferenceDate: 2000)
    let updatedAt = Date(timeIntervalSinceReferenceDate: 3000)
  }

  private struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
  }

  private static func require(_ condition: Bool, _ message: String) throws {
    guard condition else { throw Failure(message) }
  }

  private static func expectFailure(_ message: String, _ operation: () throws -> Void) throws {
    do { try operation() } catch { return }
    throw Failure(message)
  }
}
