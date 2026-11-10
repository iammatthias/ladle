import XCTest
@testable import ApronKit

/// apron-web's `markdown-format.test.ts` and `list-continue.test.ts`, with their literal values.
final class MarkdownFormatTests: XCTestCase {
    /// A draft with its selection marked: `[` and `]` around it, or `|` for a bare caret.
    private func draft(_ marked: String) -> TextEdit {
        let ns = marked as NSString
        let caret = ns.range(of: "|").location
        if caret != NSNotFound { return TextEdit(text: marked.replacingOccurrences(of: "|", with: ""), caret: caret) }
        let start = ns.range(of: "[").location
        let end = ns.range(of: "]").location - 1
        return TextEdit(text: marked.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: ""), start: start, end: end)
    }

    /// The same marking for a result, to compare as one string.
    private func marked(_ edit: TextEdit?) -> String? {
        guard let edit else { return nil }
        let ns = edit.text as NSString
        let before = ns.substring(to: edit.start), after = ns.substring(from: edit.end)
        if edit.isCaret { return before + "|" + after }
        return before + "[" + ns.substring(with: NSRange(location: edit.start, length: edit.end - edit.start)) + "]" + after
    }

    private func selected(_ edit: TextEdit) -> String {
        (edit.text as NSString).substring(with: NSRange(location: edit.start, length: edit.end - edit.start))
    }

    private func whole(_ text: String) -> TextEdit { TextEdit(text: text, start: 0, end: text.utf16.count) }

    // MARK: wrap

    func testWrapsTheSelectionAndTheSelectionStaysOnTheText() {
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("a [bold] word"), "**")), "a **[bold]** word")
    }

    func testLeavesTheSpacesAtTheSelectionsEndsOutside() {
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("a[ bold ]word"), "**")), "a **[bold]** word")
    }

    func testUnwrapsASelectionThatHasItJustOutsideOrInside() {
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("a **[bold]** word"), "**")), "a [bold] word")
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("a [**bold**] word"), "**")), "a [bold] word")
    }

    func testTellsItalicFromBoldByTheRunOfStars() {
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("a [word] b"), "*")), "a *[word]* b")
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("a *[word]* b"), "*")), "a [word] b")
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("a **[word]** b"), "*")), "a ***[word]*** b")
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("a ***[word]*** b"), "*")), "a **[word]** b")
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("a ***[word]*** b"), "**")), "a *[word]* b")
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("a [*word*] b"), "*")), "a [word] b")
    }

    func testPutsTheCaretBetweenThePairAtABareCaret() {
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("say |"), "`")), "say `|`")
    }

    func testWrapsAroundAnEmojiByItsUTF16Offsets() {
        XCTAssertEqual(marked(MarkdownFormat.wrap(draft("🍳 [pan]"), "**")), "🍳 **[pan]**")
    }

    // MARK: link

    func testMakesTheSelectionALinksLabelAndSelectsTheURL() {
        let result = MarkdownFormat.link(TextEdit(text: "see the docs here", start: 4, end: 12))
        XCTAssertEqual(result.text, "see [the docs](url) here")
        XCTAssertEqual(selected(result), "url")
    }

    func testTakesALinkOffWithItsURLOrItsLabelSelected() {
        let made = MarkdownFormat.link(TextEdit(text: "see the docs here", start: 4, end: 12))
        XCTAssertEqual(MarkdownFormat.link(made), TextEdit(text: "see the docs here", start: 4, end: 12))
        XCTAssertEqual(MarkdownFormat.link(TextEdit(text: "see [the docs](https://x.test) here", start: 5, end: 13)),
                       TextEdit(text: "see the docs here", start: 4, end: 12))
    }

    func testLabelsALinkAtABareCaretLink() {
        let result = MarkdownFormat.link(draft("see |"))
        XCTAssertEqual(result.text, "see [link](url)")
        XCTAssertEqual(selected(result), "url")
    }

    // MARK: prefixLines

    func testQuotesEveryLineTheSelectionTouchesBlankLinesTooAndKeepsThemSelected() {
        XCTAssertEqual(marked(MarkdownFormat.prefixLines(draft("intro\nfi[rst\n\nlas]t\nafter"), .quote)), "intro\n[> first\n>\n> last]\nafter")
    }

    func testUnquotesWhenEveryLineIsQuotedAlready() {
        let once = MarkdownFormat.prefixLines(draft("[one\n\ntwo]"), .quote)
        XCTAssertEqual(marked(once), "[> one\n>\n> two]")
        XCTAssertEqual(marked(MarkdownFormat.prefixLines(once, .quote)), "[one\n\ntwo]")
    }

    func testNestsAQuoteWhenOnlySomeLinesAreQuoted() {
        XCTAssertEqual(marked(MarkdownFormat.prefixLines(draft("[> said\nreply]"), .quote)), "[> > said\n> reply]")
    }

    func testLeavesTheLineAfterASelectionThatEndsAtItsStartAlone() {
        XCTAssertEqual(marked(MarkdownFormat.prefixLines(draft("[one\n]two"), .quote)), "[> one]\ntwo")
    }

    func testNumbersFromOneSkippingBlankLinesAndReplacesAnotherListsMarkers() {
        XCTAssertEqual(marked(MarkdownFormat.prefixLines(draft("[- a\n\n- b\nc]"), .number)), "[1. a\n\n2. b\n3. c]")
    }

    func testStartsAListOnTheEmptyLineABareCaretIsOn() {
        XCTAssertEqual(MarkdownFormat.prefixLines(TextEdit(text: "Plan:\n\n", caret: 7), .task), TextEdit(text: "Plan:\n\n- [ ] ", caret: 13))
        XCTAssertEqual(MarkdownFormat.prefixLines(TextEdit(text: "", caret: 0), .bullet), TextEdit(text: "- ", caret: 2))
        XCTAssertEqual(MarkdownFormat.prefixLines(TextEdit(text: "", caret: 0), .number), TextEdit(text: "1. ", caret: 3))
    }

    func testMakesAChecklistAndTakesItOffAgain() {
        XCTAssertEqual(marked(MarkdownFormat.prefixLines(draft("[- a\n1. b\nc]"), .task)), "[- [ ] a\n- [ ] b\n- [ ] c]")
        XCTAssertEqual(MarkdownFormat.prefixLines(whole("- [ ] a\n- [x] b"), .task).text, "a\nb")
        XCTAssertEqual(MarkdownFormat.prefixLines(whole("- [ ] a\n- [x] b"), .bullet).text, "- a\n- b")
    }

    func testTakesAListOffWithBlankLinesBetweenItsItems() {
        XCTAssertEqual(MarkdownFormat.prefixLines(whole("- a\n\n- b"), .bullet).text, "a\n\nb")
        XCTAssertEqual(MarkdownFormat.prefixLines(whole("1. a\n\n2. b"), .number).text, "a\n\nb")
        XCTAssertEqual(MarkdownFormat.prefixLines(whole("\n"), .bullet).text, "\n")
        XCTAssertEqual(marked(MarkdownFormat.prefixLines(draft("|\nnext"), .quote)), ">|\nnext")
    }

    func testKeepsABareCaretsPlaceInItsLine() {
        XCTAssertEqual(marked(MarkdownFormat.prefixLines(draft("one\ntw|o"), .number)), "one\n1. tw|o")
        XCTAssertEqual(marked(MarkdownFormat.prefixLines(draft("> tw|o"), .quote)), "tw|o")
        XCTAssertEqual(marked(MarkdownFormat.prefixLines(draft("|two"), .bullet)), "- |two")
    }

    // MARK: codeBlock

    func testFencesTheSelectedLinesAndKeepsThemSelected() {
        XCTAssertEqual(marked(MarkdownFormat.codeBlock(draft("run:\n[npm test\nnpm run check]\ndone"))), "run:\n```\n[npm test\nnpm run check]\n```\ndone")
    }

    func testTakesABlockOffAgain() {
        let made = MarkdownFormat.codeBlock(draft("run:\n[npm test]\ndone"))
        XCTAssertEqual(marked(MarkdownFormat.codeBlock(made)), "run:\n[npm test]\ndone")
        XCTAssertEqual(marked(MarkdownFormat.codeBlock(draft("run:\n[```\nnpm test\n```]\ndone"))), "run:\n[npm test]\ndone")
        XCTAssertEqual(marked(MarkdownFormat.codeBlock(MarkdownFormat.codeBlock(draft("run:\n|")))), "run:\n|")
    }

    func testOpensAnEmptyBlockAtABareCaretOnAnEmptyLine() {
        XCTAssertEqual(marked(MarkdownFormat.codeBlock(draft("run:\n|"))), "run:\n```\n|\n```")
    }

    // MARK: continueList

    private func enter(_ text: String) -> String? {
        marked(ListContinue.continueList(draft(text)))
    }

    func testStartsTheNextTaskUnticked() {
        XCTAssertEqual(enter("- [ ] Foo|"), "- [ ] Foo\n- [ ] |")
        XCTAssertEqual(enter("- [x] Foo|"), "- [x] Foo\n- [ ] |")
        XCTAssertEqual(enter("* [X] Foo|"), "* [X] Foo\n* [ ] |")
    }

    func testCarriesBulletsAndNumbersOnANumberOneUp() {
        XCTAssertEqual(enter("- Foo|"), "- Foo\n- |")
        XCTAssertEqual(enter("9. Foo|"), "9. Foo\n10. |")
        XCTAssertEqual(enter("1) [ ] Foo|"), "1) [ ] Foo\n2) [ ] |")
    }

    func testKeepsTheIndentationAndQuotesItIsUnder() {
        XCTAssertEqual(enter("- a\n  - [ ] b|"), "- a\n  - [ ] b\n  - [ ] |")
        XCTAssertEqual(enter("> - [ ] quoted|"), "> - [ ] quoted\n> - [ ] |")
    }

    func testSplitsAnItemAtTheCaret() {
        XCTAssertEqual(enter("- [ ] Foo| bar"), "- [ ] Foo\n- [ ] | bar")
    }

    func testEndsTheListOnAnEmptyItemWithABlankLineAfterIt() {
        XCTAssertEqual(enter("- [ ] Foo\n- [ ] |"), "- [ ] Foo\n\n|")
        XCTAssertEqual(enter("- Foo\n- |\nafter"), "- Foo\n\n|\nafter")
        XCTAssertEqual(enter("> - [ ] a\n> - [ ] |"), "> - [ ] a\n>\n> |")
        XCTAssertEqual(enter("- a\n  - |"), "- a\n\n|")
    }

    func testLeavesAListInACodeBlockAlone() {
        XCTAssertNil(enter("```\n- name: web|"))
        XCTAssertEqual(enter("```\nx\n```\n- out|"), "```\nx\n```\n- out\n- |")
    }

    func testLeavesAPlainLineBreakElsewhere() {
        XCTAssertNil(enter("Foo|"))
        XCTAssertNil(enter("-Foo|"))
        XCTAssertNil(ListContinue.continueList(TextEdit(text: "- [ ] Foo", caret: 3)))
        XCTAssertNil(ListContinue.continueList(TextEdit(text: "- Foo", start: 2, end: 5)))
    }

    // MARK: expandTask

    private func typedShort(_ text: String) -> String? {
        marked(ListContinue.expandTask(draft(text)))
    }

    func testWritesAChecklistItemTypedShortAtALinesStartOutInFull() {
        for short in ["[] ", "[ ] ", "-[] ", "-[ ] ", "- [] ", "* [] "] {
            XCTAssertEqual(typedShort(short + "|"), "- [ ] |", short)
        }
        XCTAssertEqual(typedShort("Plan:\n-[] |"), "Plan:\n- [ ] |")
        XCTAssertEqual(typedShort("  > [] |rest"), "  > - [ ] |rest")
    }

    func testLeavesTheFullFormATickedBoxAndBracketsElsewhere() {
        XCTAssertNil(typedShort("- [ ] |"))
        XCTAssertNil(typedShort("[x] |"))
        XCTAssertNil(typedShort("see [] |"))
        XCTAssertNil(ListContinue.expandTask(TextEdit(text: "[]", caret: 2)))
        XCTAssertNil(typedShort("```\n[] |"))
    }

    // MARK: typed

    func testAKeystrokeOnAListItemCarriesItOnAndTheResultIsNotOneMoreKeystroke() {
        let carried = ListContinue.typed(from: "- [ ] Foo", to: "- [ ] Foo\n")
        XCTAssertEqual(marked(carried), "- [ ] Foo\n- [ ] |")
        XCTAssertNil(ListContinue.typed(from: "- [ ] Foo", to: carried!.text))
        XCTAssertEqual(marked(ListContinue.typed(from: "-[]", to: "-[] ")), "- [ ] |")
        XCTAssertNil(ListContinue.typed(from: "Foo", to: "Foo\n"))
        XCTAssertNil(ListContinue.typed(from: "- Foo", to: "- Foo\n\n"))
    }
}
