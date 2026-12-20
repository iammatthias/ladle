@testable import ApronKit
import XCTest

/// `ext:suggest_reactions` and `ext:text_reactions` (shazow/apron 63b1bd8), after apron-web's
/// `suggest-reactions.test.ts` and `reactions.test.ts` (#376).
final class ReactionChipsTests: XCTestCase {
    private func message(_ suggest: JSONValue?, mentions: [String] = ["bob"], deleted: Bool? = nil) -> MessageSnapshot {
        MessageSnapshot(messageID: LogID("1")!, logID: LogID("1")!, roomID: "general", from: UserObject(["user_id": "publicist"])!,
                        body: ["text": "React", "mentions": .array(mentions.map(JSONValue.string))], deleted: deleted,
                        ext: suggest.map { ["suggest_reactions": $0] })
    }

    private func offered(_ suggest: JSONValue?, to viewer: String = "alice", mentions: [String] = ["bob"], deleted: Bool? = nil) -> [SuggestedReaction] {
        SuggestedReactions.offered(in: message(suggest, mentions: mentions, deleted: deleted), to: { $0 == viewer })
    }

    func testTheSpecExampleOffersItsEntriesWithLabelsOnlyToTheMentioned() {
        let suggest: JSONValue = ["emojis": ["👍", "👎", "🥷"], "scope": "mentioned",
                                  "labels": ["👍": "Publish", "👎": "Don't publish", "🥷": "Publish without my name"]]
        XCTAssertEqual(offered(suggest, to: "bob"), [SuggestedReaction(emoji: "👍", label: "Publish"),
                                                     SuggestedReaction(emoji: "👎", label: "Don't publish"),
                                                     SuggestedReaction(emoji: "🥷", label: "Publish without my name")])
        XCTAssertEqual(offered(suggest, to: "alice"), [], "Alice is not in mentions")
    }

    func testScopeAllByDefaultAndAnUnknownScopeOffersNothing() {
        XCTAssertEqual(offered(["emojis": ["👍"]]).map(\.emoji), ["👍"])
        XCTAssertEqual(offered(["emojis": ["👍"], "scope": "all"]).map(\.emoji), ["👍"])
        XCTAssertEqual(offered(["emojis": ["👍"], "scope": "admins"]), [])
        XCTAssertEqual(offered(["emojis": ["👍"], "scope": 1]), [])
    }

    func testNothingWithoutAnArrayOnATombstoneOrWithoutTheExtension() {
        XCTAssertEqual(offered(nil), [])
        XCTAssertEqual(offered(["emojis": "👍"]), [])
        XCTAssertEqual(offered(["emojis": ["👍"]], deleted: true), [])
    }

    func testEachEntryOnceInItsFirstPlaceIgnoringNonStringsAndAtMostTwelve() {
        XCTAssertEqual(offered(["emojis": ["❤️", 3, "👍", "❤", " ", "👍"]]).map(\.emoji), ["❤️", "👍"])
        let many = JSONValue.array((0 ..< 20).map { .string("[\($0)]") })
        XCTAssertEqual(offered(["emojis": many]).count, 12)
    }

    func testLabelsMatchTheirEntryWithoutFE0FAndIgnoreWhatIsNotAStringOrHasNoEntry() {
        let suggest: JSONValue = ["emojis": ["❤️", "👍", "🎉"], "labels": ["❤": "Love  it\n", "👍": 5, "🥷": "Stray"]]
        XCTAssertEqual(offered(suggest), [SuggestedReaction(emoji: "❤️", label: "Love it"), SuggestedReaction(emoji: "👍"), SuggestedReaction(emoji: "🎉")])
        XCTAssertEqual(offered(["emojis": ["👍"], "labels": ["👍"]]), [SuggestedReaction(emoji: "👍")], "labels not an object")
        let long = String(repeating: "a", count: 130)
        XCTAssertEqual(offered(["emojis": ["👍"], "labels": ["👍": .string(long)]]).first?.label, String(repeating: "a", count: 119) + "…")
    }

    func testSuggestionsComeFirstInTheSendersOrderThenTheOtherReactions() {
        let made = [ReplayStore.ReactionSummary(key: "🎉", emoji: "🎉", userIDs: ["carol"]),
                    ReplayStore.ReactionSummary(key: "👎", emoji: "👎", userIDs: ["ada", "bob"])]
        let chips = ReactionChips.chips(made, suggestions: [SuggestedReaction(emoji: "👍", label: "Publish"), SuggestedReaction(emoji: "👎", label: "Don't")])
        XCTAssertEqual(chips.map(\.emoji), ["👍", "👎", "🎉"])
        XCTAssertEqual(chips.map(\.count), [0, 2, 1])
        XCTAssertEqual(chips.map(\.isUnmade), [true, false, false])
        XCTAssertEqual(chips.map(\.label), ["Publish", "Don't", nil])
        XCTAssertEqual(ReactionChips.chips(made, suggestions: []).map(\.emoji), ["🎉", "👎"], "without suggestions, only the reactions made")
    }

    func testATextReactionIsItsTextOnOneLine() {
        XCTAssertEqual(ReactionEntry.text("[Accept]"), "Accept")
        XCTAssertEqual(ReactionEntry.text("[Not  so \u{3000}fast]"), "Not so fast")
        XCTAssertEqual(ReactionEntry.text("[\u{202E}evil]"), "evil")
        XCTAssertEqual(ReactionEntry.label("[Accept]", catalog: nil), "Accept")
    }

    func testAnEntryThatBreaksTheRulesIsNoTextReaction() {
        for entry in ["[]", "[ Accept]", "[Accept ]", "[a[b]", "[a]b]", "[a\u{7}b]", "[a\tb]", "Accept", "[Accept", ":parrot:", "[\u{200B}]"] {
            XCTAssertNil(ReactionEntry.text(entry), entry)
        }
        XCTAssertNil(ReactionEntry.text("[a]\u{301}"), "a combining mark after ] ends the entry with another scalar")
    }
}
