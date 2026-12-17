import XCTest
@testable import ApronKit

@MainActor
final class RoomEditDraftsTests: XCTestCase {
    func testAnUnsavedEditOutlivesALaunchUntilSavedOrDiscarded() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let server = UUID(), key = DraftKey(server: server, roomID: "general")
        let drafts = RoomEditDrafts(directory: directory)
        var draft = drafts.begin(key, title: "general", description: "Ship Friday")
        XCTAssertFalse(draft.isChanged)
        drafts.keep(key, draft)
        XCTAssertNil(drafts[key], "an edit that changes nothing isn't kept")

        draft.description = "Ship Monday"
        drafts.keep(key, draft)
        let relaunched = RoomEditDrafts(directory: directory)
        XCTAssertEqual(relaunched[key], draft)
        XCTAssertEqual(relaunched.begin(key, title: "general", description: "Ship Friday").description, "Ship Monday", "Edit takes it up again")
        XCTAssertNil(relaunched[DraftKey(server: UUID(), roomID: "general")], "by server")

        relaunched.discard(key)
        XCTAssertNil(RoomEditDrafts(directory: directory)[key])

        relaunched.keep(key, draft)
        relaunched.removeAll(server: server)
        XCTAssertNil(RoomEditDrafts(directory: directory)[key], "gone with its server")
    }

    func testSavingAsksOnlyBeforeReplacingSomeoneElsesChange() {
        var draft = RoomEditDraft(title: "general", description: "Ship Friday")
        draft.description = "Ship Monday"
        XCTAssertFalse(draft.replacesOthers(title: "general", description: "Ship Friday"), "unchanged since it began")
        XCTAssertTrue(draft.replacesOthers(title: "general", description: "Ship Sunday"), "someone else's description")
        XCTAssertTrue(draft.replacesOthers(title: "lobby", description: "Ship Friday"), "someone else's title")
        XCTAssertFalse(draft.replacesOthers(title: "general", description: "Ship Monday"), "they made the same change")
        draft.title = "lobby"
        XCTAssertFalse(draft.replacesOthers(title: "lobby", description: "Ship Friday"), "the same title")
    }
}
