import Foundation

/// Markdown is portable text. Redraft-specific formatting, IDs and review history belong to the
/// structured snapshot associated with the file, not to application markers in the Markdown.
public enum MarkdownDocumentCodec {
  public static func encode(
    _ article: Article, imagePath: (DocumentBlock) throws -> String?
  ) throws -> String {
    try article.validate()
    let children = Dictionary(grouping: article.blocks, by: { $0.blockNote?.parent })
    let roots = children[nil] ?? []
    var sections: [String] = []
    let hasFrontMatter = roots.first?.blockNote?.markdownLiteral == .frontMatter
    if hasFrontMatter, let first = roots.first { sections.append(first.plainText) }
    let title = article.title.components(separatedBy: .newlines).joined(separator: " ")
    if !title.trimmingCharacters(in: .whitespaces).isEmpty {
      sections.append("# " + escapeInline(title))
    }

    func render(_ block: DocumentBlock, prefix: String) throws -> String {
      let metadata = block.blockNote
      var nextPrefix = prefix
      let paragraph: String
      if metadata?.markdownLiteral != nil, block.kind == .text {
        paragraph = block.plainText
      } else {
        switch block.content {
        case .text(let text):
          let content = inlineMarkdown(editorInline(text, overlay: metadata?.inline))
          let marker: String
          if let list = text.paragraphStyle.list {
            switch list.marker {
            case .decimal: marker = "\(max(0, min(list.startingItemNumber, 999_999_999))). "
            case .bullet:
              marker =
                metadata?.variant == .checkListItem
                ? (metadata?.props["checked"] == .bool(true) ? "- [x] " : "- [ ] ") : "- "
            }
            let width = list.marker == .bullet ? 2 : marker.count
            nextPrefix = prefix + String(repeating: " ", count: width)
          } else if case .heading(let level) = text.paragraphStyle.kind {
            marker = String(repeating: "#", count: level) + " "
          } else {
            marker = metadata?.variant == .quote ? "> " : ""
          }
          let lines = content.components(separatedBy: "\n")
          let continuation = marker == "> " ? prefix + marker : nextPrefix
          let first = prefix + marker + protectParagraphStart(lines[0])
          paragraph = ([first] + lines.dropFirst().map { continuation + protectParagraphStart($0) })
            .joined(separator: "\n")

        case .image(let image):
          if let path = try imagePath(block) {
            let label = escapeInline(
              image.altText.components(separatedBy: .newlines).joined(separator: " "))
            let caption = image.caption.components(separatedBy: .newlines).joined(separator: " ")
            let title = caption.isEmpty ? "" : " \"" + escapeQuoted(caption) + "\""
            paragraph = prefix + "![\(label)](\(destination(path))\(title))"
          } else {
            guard image.data == nil, image.assetName == nil else {
              throw MarkdownDocumentError.missingImage(image.altText)
            }
            paragraph = prefix + escapeInline(image.caption)
          }

        case .table(let table):
          let grid = BlockNoteGrid(table: table, decoration: metadata?.table)
          let rows = grid.rows.map { row in
            prefix + "| "
              + row.map { inlineMarkdown($0.content, inTable: true) }
              .joined(separator: " | ") + " |"
          }
          let separators = grid.rows[0].map { cell in
            switch cell.props["textAlignment"]?.string {
            case "center": ":---:"
            case "right": "---:"
            default: "---"
            }
          }
          paragraph =
            ([rows[0], prefix + "| " + separators.joined(separator: " | ") + " |"]
            + rows.dropFirst()).joined(separator: "\n")
        }
      }
      let descendants = try (children[block.id] ?? []).map { try render($0, prefix: nextPrefix) }
      return ([paragraph] + descendants).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    sections += try roots.dropFirst(hasFrontMatter ? 1 : 0).map { try render($0, prefix: "") }
    let text = sections.filter { !$0.isEmpty }.joined(separator: "\n\n")
    return text.isEmpty ? "" : text + "\n"
  }

  /// Image resolution is delegated to the caller, and receives only relative local destinations.
  /// Remote and missing attachments remain portable Markdown source.
  public static func decode(
    _ markdown: String, fallbackTitle: String, previous: Article? = nil,
    resolveImage: (String) throws -> ImageContent?
  ) throws -> Article {
    try MarkdownDocumentReader(markdown).read(
      fallbackTitle: fallbackTitle, previous: previous, resolveImage: resolveImage)
  }

  static func inlineMarkdown(_ spans: BlockNoteInline, inTable: Bool = false) -> String {
    var output = ""
    var linked = ""
    var href: String?
    func finishLink() {
      guard let href, !linked.isEmpty else { return }
      if output.last == "!" { output.insert("\\", at: output.index(before: output.endIndex)) }
      output += "[\(linked)](\(destination(href)))"
      linked = ""
    }
    for span in spans {
      if href != span.attributes.href {
        finishLink()
        href = span.attributes.href
      }
      let text = span.text.components(separatedBy: "\n")
        .map { renderInlineLine($0, styles: span.attributes.styles) }
        .joined(separator: inTable ? "<br />" : "  \n")
      if href == nil { output += text } else { linked += text }
    }
    finishLink()
    return inTable ? output.replacingOccurrences(of: "|", with: "\\|") : output
  }

  static func imageReference(alt: String, path: String, title: String?) -> String {
    let title = title.map { " \"" + escapeQuoted($0) + "\"" } ?? ""
    return "![\(escapeInline(alt))](\(destination(path))\(title))"
  }

  private static func renderInlineLine(_ source: String, styles: BlockNoteProps) -> String {
    guard let start = source.firstIndex(where: { !$0.isWhitespace }),
      let last = source.lastIndex(where: { !$0.isWhitespace })
    else { return source }
    let end = source.index(after: last)
    let middle = String(source[start..<end])
    var text: String
    if styles["code"] == .bool(true) {
      let fence = String(repeating: "`", count: longestRun(of: "`", in: middle) + 1)
      text =
        middle.hasPrefix("`") || middle.hasSuffix("`")
        ? "\(fence) \(middle) \(fence)" : "\(fence)\(middle)\(fence)"
    } else {
      text = escapeInline(middle)
    }
    if styles["underline"] == .bool(true) { text = "<u>" + text + "</u>" }
    if styles["strike"] == .bool(true) { text = "~~" + text + "~~" }
    if styles["bold"] == .bool(true) { text = "**" + text + "**" }
    if styles["italic"] == .bool(true) { text = "*" + text + "*" }
    return String(source[..<start]) + text + String(source[end...])
  }

  static func longestRun(of character: Character, in text: String) -> Int {
    var count = 0
    var longest = 0
    for value in text {
      count = value == character ? count + 1 : 0
      longest = max(count, longest)
    }
    return longest
  }

  private static func protectParagraphStart(_ value: String) -> String {
    if let first = value.first, ["-", "+", "="].contains(first),
      value.dropFirst().first.map({ $0.isWhitespace || $0 == first }) ?? true
    {
      return "\\" + value
    }
    let suffix = value.drop(while: { $0.isASCII && $0.isNumber })
    if suffix.count != value.count, let delimiter = suffix.first, [".", ")"].contains(delimiter),
      suffix.dropFirst().first?.isWhitespace == true
    {
      return value[..<suffix.startIndex] + "\\" + suffix
    }
    return value
  }

  static func escapeInline(_ value: String) -> String {
    let special = Set("\\`*_~[]<>&#")
    return value.reduce(into: "") { text, char in
      if special.contains(char) { text.append("\\") }
      text.append(char)
    }
  }

  private static func escapeQuoted(_ value: String) -> String {
    value.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"")
  }

  private static func destination(_ value: String) -> String {
    "<"
      + value.replacingOccurrences(of: "<", with: "%3C")
      .replacingOccurrences(of: ">", with: "%3E")
      .replacingOccurrences(of: "\\", with: "%5C")
      .replacingOccurrences(of: "\n", with: "%0A")
      .replacingOccurrences(of: "\r", with: "%0D") + ">"
  }
}

private enum MarkdownDocumentError: LocalizedError {
  case missingImage(String)

  var errorDescription: String? {
    switch self {
    case .missingImage(let name): "无法将图片「\(name)」写入稿件的附件目录。"
    }
  }
}
