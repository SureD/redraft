import Foundation

struct MarkdownDocumentReader {
  private struct Run {
    let text: String
    let intent: InlinePresentationIntent
    let link: String?
    let image: URL?
    let description: String?
    let lines: ClosedRange<Int>?
    let components: [PresentationIntent.IntentType]
  }

  private struct Section {
    let identity: Int
    let table: PresentationIntent.IntentType?
    var runs: [Run]
    var components: [PresentationIntent.IntentType] { runs[0].components }
    var startsAt: Int? { runs.compactMap(\.lines?.lowerBound).min() }
  }

  private let lines: [String]
  private let sections: [Section]
  private let frontMatter: String?

  init(_ input: String) throws {
    // PresentationIntent source positions are one-based UTF-8 line and column offsets.
    let markdown = input.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    var sourceLines = markdown.components(separatedBy: "\n")
    if sourceLines.first?.hasPrefix("\u{feff}") == true {
      sourceLines[0].removeFirst()
    }
    var metadata: String?
    if sourceLines.first == "---",
      let end = sourceLines.dropFirst().firstIndex(where: { $0 == "---" || $0 == "..." })
    {
      metadata = sourceLines[...end].joined(separator: "\n")
      sourceLines.removeFirst(end + 1)
    }
    frontMatter = metadata
    lines = sourceLines
    let document = try AttributedString(
      markdown: sourceLines.joined(separator: "\n"),
      options: .init(appliesSourcePositionAttributes: true))
    var result: [Section] = []
    var noIntent = -1
    for run in document.runs {
      let text = String(document.characters[run.range])
      let components = run.presentationIntent?.components ?? []
      let table = components.first { if case .table = $0.kind { true } else { false } }
      let identity = table?.identity ?? components.first?.identity ?? noIntent
      if components.isEmpty { noIntent -= 1 }
      var source: ClosedRange<Int>?
      if let position = run.markdownSourcePosition,
        position.startLine > 0, position.endLine >= position.startLine,
        position.endLine <= sourceLines.count
      {
        source = (position.startLine - 1)...(position.endLine - 1)
      }
      let leaf = Run(
        text: text, intent: run.inlinePresentationIntent ?? [], link: run.link?.relativeString,
        image: run.imageURL, description: run.alternateDescription, lines: source,
        components: components)
      if let last = result.indices.last, result[last].identity == identity {
        result[last].runs.append(leaf)
      } else {
        result.append(Section(identity: identity, table: table, runs: [leaf]))
      }
    }
    sections = result
  }

  func read(
    fallbackTitle: String, previous: Article?, resolveImage: (String) throws -> ImageContent?
  ) throws -> Article {
    var blocks: [DocumentBlock] = []
    var claimed: Set<UUID> = []
    var listItems: [Int: UUID] = [:]
    var cursor = 0
    var title = fallbackTitle
    var readContent = false
    let byText = Dictionary(grouping: previous?.blocks ?? [], by: Signature.init)

    @discardableResult
    func add(_ block: DocumentBlock) -> UUID {
      var block = block
      if let candidates = byText[Signature(block)], candidates.count == 1,
        let old = candidates.first, !claimed.contains(old.id), sameMarkdown(old, block)
      {
        let newParent = block.blockNote?.parent
        block = old
        var metadata = block.blockNote ?? .init()
        metadata.parent = newParent
        block.blockNote = metadata == .init() ? nil : metadata
      }
      claimed.insert(block.id)
      blocks.append(block)
      return block.id
    }

    func literal(_ text: String, kind: MarkdownLiteral = .block, parent: UUID? = nil) {
      let value = text.trimmingCharacters(in: .newlines)
      guard !value.isEmpty else { return }
      var block = DocumentBlock(text: .init(string: value))
      block.blockNote = .init(parent: parent, markdownLiteral: kind)
      add(block)
    }

    func preserveGap(until next: Int) {
      guard next > cursor else { return }
      let ignored = lines[cursor..<next].drop(while: Self.isBlank).reversed()
        .drop(while: Self.isBlank).reversed()
      if !ignored.isEmpty {
        literal(ignored.joined(separator: "\n"))
        readContent = true
      }
    }

    if let frontMatter { literal(frontMatter, kind: .frontMatter) }
    var nextStarts = Array(repeating: lines.count, count: sections.count)
    var nextStart = lines.count
    for index in sections.indices.reversed() {
      nextStarts[index] = nextStart
      if let start = sections[index].startsAt { nextStart = start }
    }
    for index in sections.indices {
      let section = sections[index]
      let covered = coverage(section, from: cursor, before: max(cursor, nextStarts[index]))
      if let covered { preserveGap(until: covered.lowerBound) }
      let original = covered.map { lines[$0].joined(separator: "\n") }
      let leaf = section.components.first?.kind
      let list = section.components.compactMap { component -> (Int, Int)? in
        if case .listItem(let ordinal) = component.kind {
          (component.identity, ordinal)
        } else {
          nil
        }
      }
      let parent = list.lazy.compactMap { listItems[$0.0] }.first
      let isQuote = section.components.contains { $0.kind == .blockQuote }
      let quoteDepth = section.components.filter { $0.kind == .blockQuote }.count

      if let table = section.table, case .table(let columns) = table.kind {
        if columns.isEmpty || section.runs.contains(where: Self.opaque) || quoteDepth > 0 {
          literal(original ?? section.runs.map(\.text).joined(), parent: parent)
        } else {
          var block = Self.table(
            section.runs, columns: columns, rowCount: covered.map { $0.count - 1 } ?? 0)
          var metadata = block.blockNote ?? .init()
          metadata.parent = parent
          block.blockNote = metadata == .init() ? nil : metadata
          add(block)
        }
      } else if leaf == .thematicBreak || isCode(leaf) || quoteDepth > 1
        || section.runs.contains(where: Self.opaque)
      {
        let fallback = leaf == .thematicBreak ? "---" : section.runs.map(\.text).joined()
        literal(original ?? fallback, parent: parent)
      } else if case .header(level: 1) = leaf, !readContent, parent == nil, !isQuote,
        !section.runs.contains(where: { $0.image != nil })
      {
        title = Self.inline(section.runs).map(\.text).joined()
      } else {
        let currentList = list.first
        let startsItem = currentList.map { listItems[$0.0] == nil } ?? false
        let marker: ListStyle?
        if startsItem, let currentList {
          let ordered =
            section.components.drop(while: { $0.identity != currentList.0 }).dropFirst()
            .first?.kind == .orderedList
          marker =
            ordered
            ? ListStyle(marker: .decimal, startingItemNumber: currentList.1) : ListStyle()
        } else {
          marker = nil
        }
        if isQuote && marker != nil {
          // The editor has no block combining list-item and quote roles.
          literal(original ?? section.runs.map(\.text).joined(), parent: parent)
        } else {
          var children: [Run] = []
          var placed = false
          let fixedParent = parent
          func pushText() {
            guard !children.isEmpty else { return }
            var inline = Self.inline(children)
            var metadata = BlockNoteMetadata(parent: fixedParent)
            let kind: ParagraphKind
            if case .header(let level) = leaf, marker == nil {
              kind = .heading(level: level)
            } else {
              kind = .body
            }
            if isQuote { metadata.variant = .quote }
            if marker?.marker == .bullet,
              let first = inline.first,
              ["[ ] ", "[x] ", "[X] "].contains(String(first.text.prefix(4)))
            {
              metadata.variant = .checkListItem
              let check = !first.text.hasPrefix("[ ] ")
              if check { metadata.props["checked"] = .bool(true) }
              inline[0].text = String(first.text.dropFirst(4))
              if inline[0].text.isEmpty { inline.removeFirst() }
            }
            let style = ParagraphStyle(kind: kind, list: placed ? nil : marker)
            let text = redraftText(inline: inline, previous: nil) { _ in style }
            var block = DocumentBlock(text: text)
            if editorInline(text, overlay: nil) != inline { metadata.inline = inline }
            block.blockNote = metadata == .init() ? nil : metadata
            let id = add(block)
            if let currentList, startsItem, !placed { listItems[currentList.0] = id }
            children.removeAll(keepingCapacity: true)
            placed = true
          }

          for run in section.runs {
            guard let url = run.image else {
              children.append(run)
              continue
            }
            let path = url.relativeString
            let alt = run.text == "\u{fffc}" ? "" : run.text
            if marker != nil || isQuote || (run.link != nil) {
              // BlockNote's local images are blocks rather than inline spans.
              children.removeAll()
              literal(
                original
                  ?? MarkdownDocumentCodec.imageReference(
                    alt: alt, path: path, title: run.description), parent: parent)
              placed = true
              break
            }
            pushText()
            if url.scheme == nil, url.host == nil, !path.hasPrefix("/"),
              !path.hasPrefix("\\"), !path.isEmpty, var image = try resolveImage(path)
            {
              image.altText = alt
              image.caption = run.description ?? ""
              var block = DocumentBlock(image: image)
              if let parent { block.blockNote = .init(parent: parent) }
              add(block)
            } else {
              literal(
                MarkdownDocumentCodec.imageReference(alt: alt, path: path, title: run.description),
                parent: parent)
            }
            placed = true
          }
          pushText()
        }
      }
      if let covered { cursor = max(cursor, covered.upperBound + 1) }
      readContent = true
    }
    preserveGap(until: lines.count)
    if blocks.isEmpty { blocks.append(DocumentBlock()) }
    let marks = previous?.marks.filter { claimed.contains($0.key) } ?? [:]
    var article = Article(
      id: previous?.id ?? UUID(), title: title, blocks: blocks, marks: marks)
    if let previous, previous.title.utf8.elementsEqual(title.utf8), previous.blocks == blocks {
      article = previous
    }
    try article.validate()
    return article
  }

  private struct Signature: Hashable {
    let kind: String
    let text: String

    init(_ block: DocumentBlock) {
      kind = block.kind.rawValue
      text = block.plainText
    }
  }

  private func sameMarkdown(_ left: DocumentBlock, _ right: DocumentBlock) -> Bool {
    let lhs = left.blockNote
    let rhs = right.blockNote
    guard lhs?.markdownLiteral == rhs?.markdownLiteral, lhs?.variant == rhs?.variant,
      lhs?.props["checked"] == rhs?.props["checked"],
      left.plainText.utf8.elementsEqual(right.plainText.utf8)
    else { return false }
    switch (left.content, right.content) {
    case (.text(let a), .text(let b)):
      return a.paragraphStyle.kind == b.paragraphStyle.kind
        && a.paragraphStyle.list == b.paragraphStyle.list
        && MarkdownDocumentCodec.inlineMarkdown(editorInline(a, overlay: lhs?.inline))
          == MarkdownDocumentCodec.inlineMarkdown(editorInline(b, overlay: rhs?.inline))
    case (.image(let a), .image(let b)):
      return a.altText == b.altText && a.caption == b.caption && a.data == b.data
        && a.assetName == b.assetName
    case (.table(let a), .table(let b)):
      let first = BlockNoteGrid(table: a, decoration: lhs?.table)
      let second = BlockNoteGrid(table: b, decoration: rhs?.table)
      return a.rows == b.rows
        && zip(first.rows, second.rows).allSatisfy { a, b in
          zip(a, b).allSatisfy {
            MarkdownDocumentCodec.inlineMarkdown($0.content, inTable: true)
              == MarkdownDocumentCodec.inlineMarkdown($1.content, inTable: true)
          }
        }
    default: return false
    }
  }

  private static func table(
    _ runs: [Run], columns: [PresentationIntent.TableColumn], rowCount: Int
  ) -> DocumentBlock {
    var cells: [Int: [Int: [Run]]] = [:]
    var finalRow = max(0, rowCount - 1)
    for run in runs {
      guard
        let column = run.components.compactMap({ component -> Int? in
          if case .tableCell(let index) = component.kind { index } else { nil }
        }).first, columns.indices.contains(column)
      else { continue }
      let row = rowIndex(run)
      finalRow = max(row, finalRow)
      cells[row, default: [:]][column, default: []].append(run)
    }
    let inline = (0...finalRow).map { row in
      columns.indices.map { column in Self.inline(cells[row]?[column] ?? []) }
    }
    let table = TableContent(rows: inline.map { $0.map { $0.map(\.text).joined() } })
    var decoration = BlockNoteTableFormat()
    for (r, row) in inline.enumerated() {
      for (c, content) in row.enumerated() {
        let alignment: BlockNoteJSON?
        switch columns[c].alignment {
        case .center: alignment = .string("center")
        case .right: alignment = .string("right")
        default: alignment = nil
        }
        if content.contains(where: { $0.attributes != .init() }) || alignment != nil {
          decoration.cells[table.rowIDs[r], default: [:]][table.columnIDs[c]] = BlockNoteCell(
            content: content, props: alignment.map { ["textAlignment": $0] } ?? [:])
        }
      }
    }
    var block = DocumentBlock(table: table)
    if decoration != .init() { block.blockNote = .init(table: decoration) }
    return block
  }

  private static func rowIndex(_ run: Run) -> Int {
    run.components.compactMap { component -> Int? in
      if case .tableRow(let index) = component.kind { index } else { nil }
    }.first ?? 0
  }

  private static func inline(_ runs: [Run]) -> BlockNoteInline {
    var spans: BlockNoteInline = []
    var underline = 0
    for run in runs where run.image == nil {
      var value = run.text
      if run.intent.contains(.inlineHTML) {
        switch normalizedTag(value) {
        case "<u>": underline += 1
        case "</u>": underline = max(0, underline - 1)
        case "<br>":
          value = "\n"
          break
        default: break
        }
        if value != "\n" { continue }
      }
      var styles: BlockNoteProps = [:]
      if run.intent.contains(.stronglyEmphasized) { styles["bold"] = .bool(true) }
      if run.intent.contains(.emphasized) { styles["italic"] = .bool(true) }
      if run.intent.contains(.strikethrough) { styles["strike"] = .bool(true) }
      if run.intent.contains(.code) { styles["code"] = .bool(true) }
      if underline > 0 { styles["underline"] = .bool(true) }
      appendSpan(value, .init(styles: styles, href: run.link), to: &spans)
    }
    return spans
  }

  private static func normalizedTag(_ tag: String) -> String {
    switch tag.lowercased() {
    case "<br />", "<br/>": "<br>"
    default: tag.lowercased()
    }
  }

  private static func opaque(_ run: Run) -> Bool {
    run.intent.contains(.blockHTML)
      || (run.intent.contains(.inlineHTML)
        && !["<u>", "</u>", "<br>"].contains(normalizedTag(run.text)))
  }

  private static func isBlank(_ line: String) -> Bool {
    line.allSatisfy(\.isWhitespace)
  }

  private func isCode(_ kind: PresentationIntent.Kind?) -> Bool {
    if case .codeBlock = kind { true } else { false }
  }

  private func coverage(_ section: Section, from cursor: Int, before next: Int) -> ClosedRange<Int>?
  {
    let occupied = section.runs.compactMap(\.lines)
    guard var first = occupied.map(\.lowerBound).min(), var last = occupied.map(\.upperBound).max()
    else {
      if section.components.first?.kind == .thematicBreak {
        return lines[cursor..<next].firstIndex { line in
          let marker = line.filter { !$0.isWhitespace && $0 != ">" }
          return marker.count >= 3 && ["-", "*", "_"].contains(marker.first ?? " ")
            && marker.allSatisfy { $0 == marker.first }
        }.map { $0...$0 }
      }
      if section.runs.contains(where: { $0.image != nil }) {
        return lines[cursor..<next].firstIndex { $0.contains("![") }.map { $0...$0 }
      }
      return nil
    }
    let leaf = section.components.first?.kind
    if section.table != nil {
      let estimated = section.runs.compactMap { run -> Int? in
        guard let line = run.lines?.lowerBound else { return nil }
        let row = Self.rowIndex(run)
        return row == 0 ? line : line - row - 1
      }.min()
      if let estimated, estimated >= cursor, estimated <= first { first = estimated }
      while last + 1 < next, lines[last + 1].contains("|") { last += 1 }
    } else if isCode(leaf), first > cursor, let fence = sourceFence(lines[first - 1]) {
      first -= 1
      if last + 1 < next, let closing = sourceFence(lines[last + 1]),
        closing.first == fence.first, closing.count >= fence.count
      {
        last += 1
      }
    } else if case .header = leaf, last + 1 < next {
      let marker = lines[last + 1].trimmingCharacters(in: .whitespaces)
      if let char = marker.first, ["=", "-"].contains(char), marker.allSatisfy({ $0 == char }) {
        last += 1
      }
    }
    return first...last
  }

  private func sourceFence(_ line: String) -> String? {
    let body = line.drop(while: { $0.isWhitespace || $0 == ">" })
    guard let char = body.first, char == "`" || char == "~" else { return nil }
    let run = body.prefix(while: { $0 == char })
    return run.count >= 3 ? String(run) : nil
  }
}
