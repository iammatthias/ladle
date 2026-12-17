import XCTest
@testable import ApronKit

@MainActor
final class ComposerTabTests: XCTestCase {
    func testTheTabNamesTheSenderAndTheirTextOrTheEdit() async throws {
        let store = await PreviewFixtures.makeStore()
        let home = try XCTUnwrap(store.session(for: PreviewFixtures.homeID))
        let ada = try XCTUnwrap(home.timeline("general").first { $0.from.userID == "ada" })
        let tab = home.composerTab(for: .reply(ada.messageID))
        XCTAssertEqual(tab, .reply(userID: "ada", name: "Ada Okafor", snippet: MessageText.snippet(ada.body)))
        XCTAssertEqual(tab?.spoken, "Replying to Ada Okafor: \(MessageText.snippet(ada.body))")
        XCTAssertEqual(home.composerTab(for: .reply(LogID("1")!)), .replyToUnloaded)
        XCTAssertEqual(home.composerTab(for: .reply(LogID("1")!))?.spoken, "Replying to a message")
        XCTAssertEqual(home.composerTab(for: .edit(MessageEdit(ada)))?.spoken, "Editing message")
        XCTAssertNil(home.composerTab(for: .new))
    }
}
