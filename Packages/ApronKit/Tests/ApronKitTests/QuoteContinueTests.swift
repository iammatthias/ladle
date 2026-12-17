import XCTest
@testable import ApronKit

/// apron-web's `list-continue.test.ts` cases for quotes (#369), with `|` for the caret.
final class QuoteContinueTests: XCTestCase {
    private func enter(_ marked: String) -> String? {
        let text = marked.replacingOccurrences(of: "|", with: "")
        guard let change = QuoteContinue.continueQuote(text, at: marked.firstIndex(of: "|")!) else { return nil }
        return change.text[..<change.caret] + "|" + change.text[change.caret...]
    }

    private func paste(_ marked: String, _ pasted: String) -> String? {
        QuoteContinue.quotePasted(marked.replacingOccurrences(of: "|", with: ""), at: marked.firstIndex(of: "|")!, pasted: pasted)
    }

    func testANewLineCarriesTheQuoteOnNestedUnspacedOrIndented() {
        XCTAssertEqual(enter("> said|"), "> said\n> |")
        XCTAssertEqual(enter("> > said|"), "> > said\n> > |")
        XCTAssertEqual(enter(">said|"), ">said\n> |")
        XCTAssertEqual(enter("  > said|"), "  > said\n  > |")
        XCTAssertEqual(enter("> one| two"), "> one\n> | two", "the rest goes to the new line")
        XCTAssertEqual(enter("> ```\n> code|"), "> ```\n> code\n> |", "a code block inside the quote")
    }

    func testANewLineOnAnEmptyQuotedLineEndsOneLevel() {
        XCTAssertEqual(enter("> said\n> |"), "> said\n\n|")
        XCTAssertEqual(enter("> said\n>|"), "> said\n\n|")
        XCTAssertEqual(enter("> |"), "|")
        XCTAssertEqual(enter("> a\n>\n> |"), "> a\n>\n|")
        XCTAssertEqual(enter("> said\n> |\n> more"), "> said\n\n|\n> more")
        XCTAssertEqual(enter("> > said\n> > |"), "> > said\n>\n> |")
        XCTAssertEqual(enter("> > |"), "> |")
        XCTAssertEqual(enter("> said\n> |  "), "> said\n\n|  ", "what is after the caret stays")
    }

    func testANewLineElsewhereIsPlain() {
        XCTAssertNil(enter("plain|"))
        XCTAssertNil(enter("|> said"))
        XCTAssertNil(enter("> |> said"))
        XCTAssertNil(enter("```\n> said|"))
    }

    func testLinesPastedOnAQuotedLineAreQuoted() {
        XCTAssertEqual(paste("> |", "one\ntwo\nthree"), "one\n> two\n> three")
        XCTAssertEqual(paste("before\n> said |", "one\r\ntwo"), "one\n> two")
        XCTAssertEqual(paste("> > |", "one\ntwo"), "one\n> > two")
        XCTAssertEqual(paste(">>|", "one\ntwo"), "one\n>> two")
        XCTAssertEqual(paste("  > |", "one\ntwo"), "one\n  > two")
        XCTAssertEqual(paste("> |", "one\n\ntwo"), "one\n>\n> two")
        XCTAssertEqual(paste("> |rest", "one\n"), "one\n> ")
        XCTAssertEqual(paste("> |", "> one\n> two"), "> one\n> > two")
        XCTAssertEqual(paste("> ```\n> |", "one\ntwo"), "one\n> two")
    }

    func testOtherPastesAreLeftAlone() {
        XCTAssertNil(paste("> |", "one"))
        XCTAssertNil(paste("plain |", "one\ntwo"))
        XCTAssertNil(paste("|> quoted", "one\ntwo"))
        XCTAssertNil(paste("```\n> |", "one\ntwo"))
        XCTAssertNil(paste("> |> said", "one\ntwo"))
        XCTAssertNil(paste("    > |", "one\ntwo"), "four spaces: a code block")
        XCTAssertNil(paste("```\n> ```\n> |", "one\ntwo"), "in a fence outside the quote")
    }

    /// The field gives only its text before and after, so the change is read from the two.
    func testTheChangeIsReadFromTheTextBeforeAndAfter() {
        func typed(_ old: String, _ new: String) -> String? {
            QuoteContinue.typed(from: old, to: new).map { $0.text[..<$0.caret] + "|" + $0.text[$0.caret...] }
        }
        XCTAssertEqual(typed("> said", "> said\n"), "> said\n> |")
        XCTAssertEqual(typed("> one two", "> one\n two"), "> one\n> | two")
        XCTAssertEqual(typed("> said\n> ", "> said\n> \n"), "> said\n\n|")
        XCTAssertEqual(typed("> ", "> one\ntwo"), "> one\n> two|", "a paste")
        XCTAssertNil(typed("> said", "> said!"), "a plain key")
        XCTAssertNil(typed("plain", "plain\n"))
        XCTAssertNil(typed("> said\n> ", "> said\n"), "a deletion")
        XCTAssertEqual(typed("> said", "> said\nthree"), "> said\n> three|", "a paste that starts with its line break")
    }
}
