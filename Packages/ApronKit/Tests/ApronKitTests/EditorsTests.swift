@testable import ApronKit
import XCTest

/// EXTENSIONS.md `ext:editors`, after apron-web's `editors.test.ts`.
final class EditorsTests: XCTestCase {
    private func message(ext: JSONValue? = ["editors": ["body.text": "mentioned"]], deleted: Bool? = nil) -> MessageSnapshot {
        MessageSnapshot(messageID: LogID("1")!, logID: LogID("2")!, roomID: "general", from: UserObject(["user_id": "alice"])!,
                        body: ["text": "- [ ] soup", "format": "markdown", "mentions": ["bob"]], deleted: deleted, ext: ext)
    }

    func testLetsThoseAMessageMentionsEditTheTextItSharesButNotItsSenderAsASharerNorAnyoneElse() {
        XCTAssertTrue(Editors.sharesText(message()))
        XCTAssertTrue(Editors.mayEditText(message(), userID: "bob"))
        XCTAssertFalse(Editors.mayEditText(message(), userID: "carol"))
        XCTAssertFalse(Editors.mayEditText(message(), userID: "alice"))
        XCTAssertFalse(Editors.mayEditText(message(), userID: nil))
    }

    func testSharesNothingWithoutTheGrantWithAValueItDoesNotKnowOrOnceDeleted() {
        XCTAssertFalse(Editors.mayEditText(message(ext: nil), userID: "bob"))
        XCTAssertFalse(Editors.mayEditText(message(ext: ["editors": ["body.text": "everyone"]]), userID: "bob"))
        XCTAssertFalse(Editors.mayEditText(message(ext: ["editors": "mentioned"]), userID: "bob"))
        XCTAssertFalse(Editors.mayEditText(message(deleted: true), userID: "bob"))
    }

    func testReadsWhoSavedASnapshotWhenNotItsSender() {
        XCTAssertNil(Editors.editedBy(message()))
        XCTAssertEqual(Editors.editedBy(message(ext: ["editors": ["body.text": "mentioned", "edited_by": "bob"]])), "bob")
        XCTAssertNil(Editors.editedBy(message(ext: ["editors": ["edited_by": "alice"]])))
        XCTAssertNil(Editors.editedBy(message(ext: ["editors": ["edited_by": 7]])))
    }

    func testTheGrantANewMessageSends() {
        XCTAssertEqual(Editors.sharedText, ["editors": ["body.text": "mentioned"]])
    }
}
