import Foundation
import RedraftCore
import XCTest

final class MarkdownDocumentCodecTests: XCTestCase {
  func testPortableMarkdownReadsImagesNestedListsSharedStylesAndTables() throws {
    let image = Data([7, 8, 9])
    let markdown = """
      # 写作 📚

      **Bold**, *italic*, ~~strike~~, `code`, and [a link](other.md).
      second line.

      - [x] 一
        - Nested
      - 二

      > Quoted

      | Abc | **数量** |
      | --- | ---: |
      | a\\|b | `four` |
      | a\\\\\\|b | Five |

      ![肖像](<assets/space%20and%20a.png> "图注")

      最后一段
      """
    var requested: [String] = []
    let article = try MarkdownDocumentCodec.decode(markdown, fallbackTitle: "Filename") { path in
      requested.append(path)
      return ImageContent(data: image)
    }
    XCTAssertEqual(article.title, "写作 📚")
    XCTAssertEqual(requested, ["assets/space%20and%20a.png"])
    XCTAssertEqual(article.blocks.compactMap(\.image).first?.caption, "图注")
    XCTAssertEqual(
      article.blocks.compactMap(\.table).first?.rows,
      [["Abc", "数量"], ["a|b", "four"], ["a\\|b", "Five"]])
    let output = try MarkdownDocumentCodec.encode(article) { _ in "assets/new.png" }
    XCTAssertTrue(output.contains("- [x] 一\n\n  - Nested"))
    XCTAssertTrue(output.contains("> Quoted"))
    XCTAssertTrue(output.contains("**Bold**, *italic*, ~~strike~~, `code`"))
    XCTAssertTrue(output.contains("[a link](<other.md>)"))
    XCTAssertTrue(output.contains("| Abc | **数量** |"))
    XCTAssertTrue(output.contains("![肖像](<assets/new.png> \"图注\")"))
    let reopened = try MarkdownDocumentCodec.decode(output, fallbackTitle: "New", previous: article)
    {
      _ in ImageContent(data: image)
    }
    XCTAssertEqual(reopened, article)
    XCTAssertNoThrow(try BlockNoteDocument.encode(reopened.blocks))
  }

  func testPreservesRawSourceAndNeverFetchesRemoteImages() throws {
    let markdown = """
      ---
      tags:
        - writing
      description: Notes kept outside the app
      ---

      # Existing draft

      Text before.

      <!-- comment intentionally retained -->

      ```swift
      // Keep a language fence.
      let value = "写作"
      ```

      ![Remote](https://example.org/photo.jpg "Image title")

      -\u{20}

      [unused]: https://example.org/unused

      Text after.
      """
    let article = try MarkdownDocumentCodec.decode(markdown, fallbackTitle: "File") { path in
      XCTFail("Should not attempt to resolve \(path)")
      return nil
    }
    XCTAssertEqual(article.title, "Existing draft")
    let new = try MarkdownDocumentCodec.encode(article) { _ in nil }
    XCTAssertTrue(new.hasPrefix("---\ntags:\n"))
    XCTAssertTrue(new.contains("<!-- comment intentionally retained -->"))
    XCTAssertTrue(new.contains("```swift\n// Keep a language fence.\nlet value = \"写作\"\n```"))
    XCTAssertTrue(new.contains("![Remote](<https://example.org/photo.jpg> \"Image title\")"))
    XCTAssertTrue(new.contains("[unused]: https://example.org/unused"))

    var changed = article
    let paragraph = try XCTUnwrap(article.blocks.last)
    changed.blocks[changed.blocks.count - 1] = DocumentBlock(
      id: paragraph.id, text: .init(string: "新版"))
    let saved = try MarkdownDocumentCodec.encode(changed) { _ in nil }
    XCTAssertTrue(saved.contains("新版"))
    XCTAssertTrue(saved.contains("<!-- comment intentionally retained -->"))
  }

  func testNewVisibleMarkdownDoesNotTurnLiteralTextIntoMarkup() throws {
    let plain = Article(
      title: "Project #",
      blocks: [
        DocumentBlock(text: .init(string: "- words")),
        DocumentBlock(text: .init(string: "1. points\n2. lines")),
        DocumentBlock(text: .init(string: "<b> literal &amp; [text]")),
        DocumentBlock(text: .init(string: "👩🏽‍💻 Cafe\u{301}")),
      ])
    let output = try MarkdownDocumentCodec.encode(plain) { _ in nil }
    let reopened = try MarkdownDocumentCodec.decode(output, fallbackTitle: "") { _ in nil }
    XCTAssertEqual(reopened.title, plain.title)
    XCTAssertEqual(reopened.blocks.map(\.plainText), plain.blocks.map(\.plainText))
  }

  func testMovingAnUnchangedParagraphRetainsItsMarkAndChangedParagraphDoesNot() throws {
    let old = try MarkdownDocumentCodec.decode(
      "# Draft\n\nOld.\n\nMarked.\n", fallbackTitle: "File"
    ) { _ in nil }
    var source = old
    source.marks[old.blocks[0].id] = "old mark"
    source.marks[old.blocks[1].id] = "preserved mark"
    let imported = try MarkdownDocumentCodec.decode(
      "# Draft\n\nMarked.\n\nEdited.\n", fallbackTitle: "File", previous: source
    ) { _ in nil }
    XCTAssertEqual(imported.id, old.id)
    XCTAssertNotEqual(imported.revisionID, old.revisionID)
    XCTAssertEqual(imported.blocks.first?.id, old.blocks[1].id)
    XCTAssertEqual(imported.marks, [old.blocks[1].id: "preserved mark"])
  }
}
