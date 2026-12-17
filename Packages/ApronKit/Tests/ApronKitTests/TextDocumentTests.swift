import XCTest
@testable import ApronKit

final class TextDocumentTests: XCTestCase {
    func testTheNameSaysHowTheViewerShowsAFile() {
        XCTAssertEqual(["README.md", "notes.MARKDOWN", "a.mdown", "b.mkd", " c.md "].map(TextDocument.kind(of:)), Array(repeating: .markdown, count: 5))
        XCTAssertEqual(TextDocument.kind(of: "log.txt"), .text)
        XCTAssertNil(TextDocument.kind(of: "photo.png"))
        XCTAssertNil(TextDocument.kind(of: "md"))
        XCTAssertNil(TextDocument.kind(of: "notes.md.zip"))
    }

    func testTheTextIsReadAsUTF8UpToAMegabyte() {
        XCTAssertEqual(TextDocument.text(of: Data("\u{FEFF}# Hi\n".utf8)), "# Hi\n", "the byte order mark goes")
        XCTAssertEqual(TextDocument.text(of: Data([0x61, 0xFF, 0x62])), "a\u{FFFD}b")
        XCTAssertEqual(TextDocument.text(of: Data(count: 1024 * 1024))?.count, 1024 * 1024)
        XCTAssertNil(TextDocument.text(of: Data(count: 1024 * 1024 + 1)), "past 1 MB isn't rendered")
    }
}
