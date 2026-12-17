import XCTest
@testable import ApronKit

/// Markdown `||text||` spoilers, with apron-web's cases (#294).
final class SpoilersTests: XCTestCase {
    /// The rendered text with each spoiler in `[…]`, chips and all.
    private func shown(_ markdown: String) -> String {
        let text = MessageText.attributed(["text": .string(markdown), "format": "markdown"], mentions: ["alice": "Alice"])
        var out = ""
        var open = false
        for run in text.runs {
            let hidden = run[SpoilerKey.self] != nil
            if hidden != open { out += hidden ? "[" : "]" }
            open = hidden
            out += String(text[run.range].characters)
        }
        return out + (open ? "]" : "")
    }

    func testBarsHideTheTextBetweenThem() {
        XCTAssertEqual(shown("The butler ||did it||."), "The butler [did it].")
        XCTAssertEqual(shown("**||bold||** ||*it*|| ||`code`||"), "[bold] [it] [code]")
        XCTAssertEqual(shown("||a ||b|| c||"), "[a b c]", "one inside another is part of it")
        XCTAssertEqual(shown("||a ||b c||"), "||a [b c]")
        XCTAssertEqual(shown("|||odd|||"), "|[odd]|")
    }

    func testASpoilerHoldsLinksAndMentions() {
        let text = MessageText.attributed(["text": "||see [here](https://example.com) @alice||", "format": "markdown"], mentions: ["alice": "Alice"])
        XCTAssertTrue(text.runs.allSatisfy { $0[SpoilerKey.self] == 0 })
        XCTAssertEqual(text.runs.compactMap(\.link).map(\.absoluteString), ["https://example.com", "apron:?user=alice"])
        XCTAssertEqual(text.runs.compactMap { $0[MentionKey.self]?.userID }, ["alice"])
    }

    func testBarsThatOpenOrCloseNothingStayAsWritten() {
        for source in ["a || b", "a || b||", "a | b", "||open", "shut||", "||\n||"] {
            XCTAssertEqual(shown(source), source, source)
        }
        XCTAssertEqual(shown("`||code||`"), "||code||", "in code")
        XCTAssertEqual(MessageText.attributed(["text": "||plain||"]).runs.count { $0[SpoilerKey.self] != nil }, 0, "Markdown only")
    }

    func testPlainTextShowsNoneOfASpoiler() {
        XCTAssertEqual(MessageText.plain(["text": "The butler ||did **it**|| and ||a ||b|| c||.", "format": "markdown"]), "The butler ▒▒▒▒▒ and ▒▒▒▒▒.")
        XCTAssertEqual(MessageText.plain(["text": "a || b", "format": "markdown"]), "a || b")
        XCTAssertEqual(MessageText.plain(["text": "- [ ] Buy ||a gift||\n- [x] ||Wrap|| it", "format": "markdown"]), "Buy ▒▒▒▒▒\n▒▒▒▒▒ it", "a task's marker goes, its spoiler masked")
        XCTAssertEqual(MessageText.snippet(["text": "||Rosebud|| was the sled", "format": "markdown"]), "▒▒▒▒▒ was the sled")
        XCTAssertEqual(MessageText.maskingSpoilers("||a|| and ||b c|| then a || b", as: "spoiler"), "spoiler and spoiler then a || b")
    }

    func testALinkInASpoilerGetsNoPreview() {
        let message = MessageSnapshot(messageID: LogID("1")!, logID: LogID("1")!, roomID: "general", from: UserObject(["user_id": "ada"])!,
                                      body: ["text": "||https://example.com/plot|| and https://example.org", "format": "markdown"])
        XCTAssertEqual(message.unfurlURL?.absoluteString, "https://example.org")
    }

    func testLiveTextClosesAnOpenSpoiler() {
        XCTAssertEqual(LiveMarkdown.settle("The butler ||did"), "The butler ||did||")
        XCTAssertEqual(LiveMarkdown.settle("The butler ||"), "The butler ")
        XCTAssertEqual(LiveMarkdown.settle("a || b"), "a || b")
        XCTAssertEqual(LiveMarkdown.settle("||a `c`|| b"), "||a `c`|| b")
    }
}
