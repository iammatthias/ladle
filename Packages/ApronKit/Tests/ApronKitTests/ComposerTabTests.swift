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
        XCTAssertEqual(ComposerTab.reply(userID: "ada", name: "Ada", snippet: "").spoken, "Replying to Ada")
    }

    func testADeletedMessageOrOneWithOnlyFilesSaysSo() async throws {
        let store = await PreviewFixtures.makeStore()
        let home = try XCTUnwrap(store.session(for: PreviewFixtures.homeID))
        let all = ["general", PreviewFixtures.busyRoomID, PreviewFixtures.mediaRoomID].flatMap { home.timeline($0) }
        let deleted = try XCTUnwrap(all.compactMap(\.replyTo).first { home.store.message($0)?.isTombstone == true })
        guard case .reply(_, _, let gone) = home.composerTab(for: .reply(deleted)) else { return XCTFail() }
        XCTAssertEqual(gone, "Deleted message")
        let filesOnly = try XCTUnwrap(all.first { !$0.isTombstone && MessageText.snippet($0.body).isEmpty && MessageText.embedsLabel($0.body) != nil })
        guard case .reply(_, _, let files) = home.composerTab(for: .reply(filesOnly.messageID)) else { return XCTFail() }
        XCTAssertEqual(files, MessageText.embedsLabel(filesOnly.body))
    }
}
