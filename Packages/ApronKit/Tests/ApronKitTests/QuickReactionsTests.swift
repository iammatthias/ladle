import XCTest
@testable import ApronKit

final class QuickReactionsTests: XCTestCase {
    func testRemembersTheLatestFirstEachOnceAndAsManyAsTheMenuTakes() {
        XCTAssertEqual(QuickReactions.remember("🎉", in: ["👍", "❤️", "😂"]), ["🎉", "👍", "❤️"])
        XCTAssertEqual(QuickReactions.remember("❤", in: ["👍", "❤️", "😂"]), ["❤", "👍", "😂"])
        XCTAssertEqual(QuickReactions.remember(":pan:", in: ["👍"]), ["👍"])
    }

    func testShowsYourLatestThenTheDefaultsYouHaventUsed() {
        XCTAssertEqual(QuickReactions.shown([]), ["👍", "❤️", "😂"])
        XCTAssertEqual(QuickReactions.shown(["🎉"]), ["🎉", "👍", "❤️"])
        XCTAssertEqual(QuickReactions.shown(["❤", ":pan:"]), ["❤", "👍", "😂"])
    }
}
