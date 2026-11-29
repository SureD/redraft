import Foundation
import RedraftCore
import UniformTypeIdentifiers

struct NotionAttachment: Sendable {
  let id: UUID
  let data: Data
  let mime: String
  let filename: String
}

/// Reads the same structured block tree that Redraft sends to its editor. Publishing never
/// passes local attachment paths or the user’s private rewrite notes to Notion.
@MainActor
struct NotionArticleContent {
  typealias JSON = [String: Any]

  struct Node {
    let type: String
    var properties: JSON
    var children: [Node] = []
    var attachment: NotionAttachment? = nil

    var firstUnsentChild: Int { type == "table" ? 1 : 0 }

    func payload(upload: UUID?) -> JSON {
      var fields = properties
      if attachment != nil {
        fields["type"] = "file_upload"
        fields["file_upload"] = ["id": (upload ?? UUID.zero).uuidString.lowercased()]
      }
      if type == "table", let row = children.first {
        fields["children"] = [row.payload(upload: nil)]
      }
      return ["object": "block", "type": type, type: fields]
    }
  }

  private let title: [JSON]
  private let roots: [Node]

  init(article: Article, title: String) throws {
    let raw = try BlockNoteDocument.encode(article.blocks)
    guard let source = try JSONSerialization.jsonObject(with: raw) as? [JSON] else {
      throw NotionFailure.unsupportedContent
    }
    let images = Dictionary(
      uniqueKeysWithValues: article.blocks.compactMap { block in
        block.image.map { (block.id, $0) }
      })
    self.title = try Self.richText(title)
    roots = try Self.nodes(source, images: images)
  }

  func createBody(parent: UUID, roots nodes: [Node], uploads: [UUID: UUID]) throws -> Data {
    let data = try JSONSerialization.data(withJSONObject: [
      "parent": ["type": "page_id", "page_id": parent.uuidString.lowercased()],
      "properties": ["title": ["type": "title", "title": title]],
      "notifications": ["mode": "silent"],
      "children": nodes.map { $0.payload(upload: $0.attachment.flatMap { uploads[$0.id] }) },
    ])
    guard data.count <= 500_000 else { throw NotionFailure.oversizedContent }
    return data
  }

  func appendBody(_ nodes: [Node], uploads: [UUID: UUID]) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
      "children": nodes.map { $0.payload(upload: $0.attachment.flatMap { uploads[$0.id] }) },
      "notifications": ["mode": "silent"],
    ])
  }

  func children(at path: [Int]) throws -> [Node] {
    var nodes = roots
    for index in path {
      guard nodes.indices.contains(index) else { throw NotionFailure.unusableQueue }
      nodes = nodes[index].children
    }
    return nodes
  }

  /// Notion caps each children array at 100 and an HTTP body at 500 KB. Leave space
  /// for a page title and parent metadata, then start the next batch at the same cursor.
  func batch(at path: [Int], offset: Int) throws -> [Node] {
    let nodes = try children(at: path)
    guard (0...nodes.count).contains(offset) else { throw NotionFailure.unusableQueue }
    var result: [Node] = []
    var bytes = 0
    for node in nodes.dropFirst(offset).prefix(100) {
      let size = try JSONSerialization.data(withJSONObject: node.payload(upload: nil)).count + 1
      guard size <= 400_000 else { throw NotionFailure.oversizedContent }
      guard bytes + size <= 400_000 else { break }
      result.append(node)
      bytes += size
    }
    return result
  }

  var attachmentSizes: [Int] {
    func sizes(_ nodes: [Node]) -> [Int] {
      nodes.flatMap { node in
        (node.attachment.map { [$0.data.count] } ?? []) + sizes(node.children)
      }
    }
    return sizes(roots)
  }

  private static func nodes(_ source: [JSON], images: [UUID: ImageContent]) throws -> [Node] {
    try source.flatMap { block in
      guard let type = block["type"] as? String else { throw NotionFailure.unsupportedContent }
      let props = block["props"] as? JSON ?? [:]
      let children = try nodes(block["children"] as? [JSON] ?? [], images: images)
      let content = block["content"]
      switch type {
      case "image":
        guard let id = (block["id"] as? String).flatMap(UUID.init(uuidString:)) else {
          throw NotionFailure.invalidImage
        }
        let image = images[id]
        guard let bytes = image?.data, let mime = EditorImages.mime(of: bytes),
          let ext = UTType(mimeType: mime)?.preferredFilenameExtension
        else { throw NotionFailure.invalidImage }
        let note = image?.caption.isEmpty == false ? (image?.caption ?? "") : (image?.altText ?? "")
        return [
          Node(
            type: "image", properties: ["caption": try richText(note)],
            attachment: NotionAttachment(
              id: id, data: bytes, mime: mime, filename: id.uuidString.lowercased() + "." + ext))
        ] + children
      case "table":
        guard let table = content as? JSON, let rows = table["rows"] as? [JSON],
          let first = rows.first?["cells"] as? [Any], !first.isEmpty
        else { throw NotionFailure.unsupportedContent }
        let tableRows = try rows.map { row in
          guard let cells = row["cells"] as? [Any], cells.count == first.count else {
            throw NotionFailure.unsupportedContent
          }
          let fields = try cells.map { cell in try richText((cell as? JSON)?["content"] ?? cell) }
          return Node(type: "table_row", properties: ["cells": fields])
        }
        return [
          Node(
            type: "table",
            properties: [
              "table_width": first.count,
              "has_column_header": (table["headerRows"] as? Int ?? 0) > 0,
              "has_row_header": (table["headerCols"] as? Int ?? 0) > 0,
            ], children: tableRows)
        ] + children
      default:
        return try [textBlock(type, props: props, content: content, children: children)]
      }
    }
  }

  private static func textBlock(_ type: String, props: JSON, content: Any?, children: [Node])
    throws -> Node
  {
    var fields: JSON = ["rich_text": try richText(content)]
    let kind: String
    switch type {
    case "paragraph": kind = "paragraph"
    case "heading":
      kind = "heading_\(min(props["level"] as? Int ?? 1, 3))"
      if !children.isEmpty { fields["is_toggleable"] = true }
    case "bulletListItem": kind = "bulleted_list_item"
    case "numberedListItem": kind = "numbered_list_item"
    case "checkListItem":
      kind = "to_do"
      fields["checked"] = props["checked"] as? Bool ?? false
    case "quote": kind = "quote"
    default: throw NotionFailure.unsupportedContent
    }
    if let color = color(props) { fields["color"] = color }
    return Node(type: kind, properties: fields, children: children)
  }

  private static func richText(_ content: Any?) throws -> [JSON] {
    func fragments(_ content: Any?, href: String?) throws -> [JSON] {
      if content == nil { return [] }
      if let text = content as? String { return spans(text, href: href, styles: [:]) }
      guard let runs = content as? [JSON] else { throw NotionFailure.unsupportedContent }
      return try runs.flatMap { run in
        if run["type"] as? String == "link" {
          return try fragments(run["content"], href: run["href"] as? String)
        }
        guard let text = run["text"] as? String else { throw NotionFailure.unsupportedContent }
        return spans(text, href: href, styles: run["styles"] as? JSON ?? [:])
      }
    }
    let result = try fragments(content, href: nil)
    guard result.count <= 100 else { throw NotionFailure.oversizedContent }
    return result
  }

  private static func spans(_ text: String, href: String?, styles: JSON) -> [JSON] {
    var annotations: JSON = [:]
    for key in ["bold", "italic", "underline", "code"] where styles[key] as? Bool == true {
      annotations[key] = true
    }
    if styles["strike"] as? Bool == true { annotations["strikethrough"] = true }
    if let color = color(styles) { annotations["color"] = color }
    var chunks: [String] = []
    var current = ""
    var count = 0
    for scalar in text.unicodeScalars {
      let size = scalar.value <= 0xFFFF ? 1 : 2
      if count + size > 1900 {
        chunks.append(current)
        current = ""
        count = 0
      }
      current.unicodeScalars.append(scalar)
      count += size
    }
    if !current.isEmpty { chunks.append(current) }
    return chunks.map { chunk in
      var value: JSON = ["content": chunk]
      if let href, let url = URL(string: href),
        ["http", "https", "mailto", "tel"].contains(url.scheme),
        href.utf16.count <= 2000
      {
        value["link"] = ["url": href]
      }
      var item: JSON = ["type": "text", "text": value]
      if !annotations.isEmpty { item["annotations"] = annotations }
      return item
    }
  }

  private static func color(_ props: JSON) -> String? {
    let colors = ["gray", "brown", "orange", "yellow", "green", "blue", "purple", "pink", "red"]
    if let bg = props["backgroundColor"] as? String, colors.contains(bg) {
      return bg + "_background"
    }
    if let text = props["textColor"] as? String, colors.contains(text) { return text }
    return nil
  }
}

extension UUID {
  fileprivate static let zero = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
}
