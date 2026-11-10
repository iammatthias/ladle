import ApronKit
import XCTest

/// Ticking a task list item rewrites the one character between its brackets, after apron-web's
/// `task-list.test.ts`.
final class TaskListTests: XCTestCase {
    func testChecksAndUnchecksTheMarkerOnALineLeavingTheRestAsWritten() {
        let source = "- [ ] Foo\n- [x] Bar"
        XCTAssertEqual(TaskList.toggled(source, line: 0, done: true), "- [x] Foo\n- [x] Bar")
        XCTAssertEqual(TaskList.toggled(source, line: 1, done: false), "- [ ] Foo\n- [ ] Bar")
    }

    func testFindsTheMarkerAfterQuotesNumbersAndIndentation() {
        XCTAssertEqual(TaskList.toggled("intro\r\n\r\n> 1. a\r\n>    - [X] deep", line: 3, done: false), "intro\r\n\r\n> 1. a\r\n>    - [ ] deep")
        XCTAssertEqual(TaskList.toggled("* \t[ ] tab", line: 0, done: true), "* \t[x] tab")
        XCTAssertEqual(TaskList.toggled("a\rb\r- [ ] c", line: 2, done: true), "a\rb\r- [x] c")
    }

    func testFindsTheMarkerPastBidiOverridesAndKeepsThem() {
        XCTAssertEqual(TaskList.toggled("- \u{202A}[ ] milk\u{202C}", line: 0, done: true), "- \u{202A}[x] milk\u{202C}")
        XCTAssertEqual(TaskList.toggled("-\u{202E} [\u{202D} ] x", line: 0, done: true), "-\u{202E} [\u{202D}x] x")
    }

    func testSavesNothingForALineWithoutAMarkerOrOneAlreadyAsAsked() {
        XCTAssertNil(TaskList.toggled("- [ ] Foo", line: 1, done: true))
        XCTAssertNil(TaskList.toggled("- Foo [ ]", line: 0, done: true))
        XCTAssertNil(TaskList.toggled("- [x] Foo", line: 0, done: true))
    }

    func testTheLineAMessageShowsIsTheLineToggledRewrites() {
        let source = "a\n\n- b\n  - [ ] c\n\n> - [x] d"
        func tasks(_ blocks: [MessageBlock]) -> [MessageTask] {
            blocks.flatMap { block -> [MessageTask] in
                switch block {
                case .quote(let inner): tasks(inner)
                case .list(_, _, let items): items.flatMap { ($0.task.map { [$0] } ?? []) + tasks($0.blocks) }
                default: []
                }
            }
        }
        let shown = tasks(MessageText.blocks(["text": .string(source), "format": "markdown"]))
        XCTAssertEqual(shown, [MessageTask(done: false, line: 3), MessageTask(done: true, line: 5)])
        XCTAssertEqual(TaskList.toggled(source, line: 3, done: true), "a\n\n- b\n  - [x] c\n\n> - [x] d")
        XCTAssertEqual(TaskList.toggled(source, line: 5, done: false), "a\n\n- b\n  - [ ] c\n\n> - [ ] d")
    }

    func testAPlainPreviewReadsATaskWithoutItsMarker() {
        XCTAssertEqual(MessageText.plain(["text": "- [ ] Foo\n- [x] **Bar**", "format": "markdown"]), "Foo\nBar")
        XCTAssertEqual(MessageText.plain(["text": "- \\[ ] escaped\n- [x]no", "format": "markdown"]), "[ ] escaped\n[x]no")
    }
}
