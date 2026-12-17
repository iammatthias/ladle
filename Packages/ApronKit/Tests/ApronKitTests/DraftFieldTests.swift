import XCTest
@testable import ApronKit

@MainActor
final class DraftFieldTests: XCTestCase {
    private func home() async throws -> ServerSession {
        let store = await PreviewFixtures.makeStore()
        return try XCTUnwrap(store.session(for: PreviewFixtures.homeID))
    }

    func testTheQueryIsWhatTheEndOfTheTextTypes() async throws {
        let home = try await home()
        let edit = DraftField(mode: .edit(MessageEdit(home.timeline("general")[0])), text: "/inv")
        XCTAssertEqual(["/inv", "/inv x", "//inv", "Thanks @", "hi @ad", "line\n@ad", "Lunch :pa", ":", "Lunch :p a", "Moving this to #s", "a#s", "plain", ""]
            .map { DraftField(text: $0).query }, [.command("inv"), .command("inv x"), nil, .mention(""), .mention("ad"), nil, .emoji("pa"), nil, nil, .room("s"), nil, nil, nil])
        XCTAssertNil(edit.query, "an edit is never a command")
        XCTAssertEqual(DraftField(mode: edit.mode, text: "Thanks @").query, .mention(""), "an edit lists people")
        XCTAssertEqual(DraftField(mode: edit.mode, text: "Lunch :pa").query, .emoji("pa"))
        XCTAssertEqual(DraftField(mode: edit.mode, text: "see #s").query, .room("s"))
    }

    func testSuggestionsListTheRoomsOtherMembersEmojiAndRooms() async throws {
        let home = try await home()
        func people(_ text: String) -> [String]? {
            guard case .mentions(let found) = home.suggestions(for: DraftField(text: text), in: "general") else { return nil }
            return found.compactMap { if case .person(let person) = $0 { person.userID } else { nil } }
        }
        XCTAssertEqual(people("Thanks @"), ["ada", "eunji", "bram", "chiara", "dev"], "in the member list's order, never you")
        XCTAssertEqual(people("@CH"), ["chiara"], "by name, ignoring case")
        XCTAssertEqual(people("@eun"), ["eunji"])
        XCTAssertNil(people("@zed"))
        XCTAssertNil(home.suggestions(for: DraftField(text: "@zed"), in: "general"), "nothing matches, no list")
        guard case .emoji(let emoji) = home.suggestions(for: DraftField(text: "Lunch :pa"), in: "kitchen") else { return XCTFail("emoji") }
        XCTAssertEqual(emoji.map(\.inserted), [":partyparrot:", ":smilingpan:", "🇵🇦", "🎤", "💯", "👽", "🎨", "🧑‍🎨"], "custom ones by name first, then the standard ones")
        guard case .rooms(let rooms) = home.suggestions(for: DraftField(text: "Moving this to #s"), in: "general") else { return XCTFail("rooms") }
        XCTAssertEqual(rooms.map(\.title), ["Icon sketches", "2024 offsite", "Benchmarks", "design", "Docs", "Icons v1", "Load test", "ops"], "a word starting with s first, at most 8")
        guard case .commands(let own) = home.suggestions(for: DraftField(text: "/inv"), in: "general") else { return XCTFail("own commands") }
        XCTAssertEqual(own.map(\.command.name), ["invite"], "Ladle's own before the server's list arrives")
        await home.loadCommands(in: "general")
        for _ in 0 ..< 100 where home.commands == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(home.commands?.listed, true, "the home server lists them as data (ext:command_list)")
        guard case .commands(let commands) = home.suggestions(for: DraftField(text: "/inv"), in: "general") else { return XCTFail("commands") }
        XCTAssertEqual(commands.map(\.command.name), ["invite-bot", "invite-device", "invite"], "the server's in its order, then Ladle's own")
    }

    func testPickingPutsTheChoiceInPlaceOfWhatIsTyped() async throws {
        let home = try await home()
        var field = DraftField(text: "Thanks @ad")
        field.insert(mention: "ada", named: "Ada")
        XCTAssertEqual(field.text, "Thanks @Ada ")
        XCTAssertEqual(field.mentions, ["ada": "Ada"])
        var emoji = DraftField(text: "Lunch :pa")
        emoji.insert(EmojiSuggestion(try XCTUnwrap(home.emojiCatalog?.offered.first { $0.key == ":partyparrot:" })))
        XCTAssertEqual(emoji.text, "Lunch :partyparrot:")
        var room = DraftField(text: "Moving this to #s")
        room.insert(room: "design")
        XCTAssertEqual(room.text, "Moving this to #design ")
        var command = DraftField(text: "/inv")
        command.insert(ServerCommand(name: "invite-device", hint: "list|add|remove [<id>]", description: "A token"))
        XCTAssertEqual(command.text, "/invite-device ")
    }

    func testAMentionGoesWhileTheTextShowsIt() {
        var field = DraftField(text: "  @Ada and @Bram  ", mentions: ["ada": "Ada", "bram": "Bram", "chiara": "Chiara"])
        XCTAssertEqual(field.sentText, "@Ada and @Bram")
        XCTAssertEqual(field.sentMentions(), ["ada", "bram"])
        field.text = "@Bram"
        XCTAssertEqual(field.sentMentions(), ["bram"])
    }

    func testAnEditOpensWithTheMentionsItsTextShows() async throws {
        let home = try await home()
        let mention = try XCTUnwrap(home.timeline("general").first { !$0.mentionIDs.isEmpty })
        let field = DraftField(editing: mention, in: home)
        XCTAssertEqual(field.text, "@Sam can you review the icon PR before then? It's small, mostly the ladle glyph at 20 pt.")
        XCTAssertEqual(field.mentions, ["sam": "Sam"])
        XCTAssertEqual(field.editing?.messageID, mention.messageID)
        XCTAssertTrue(field.isEdit)
        let plain = try XCTUnwrap(home.timeline("general").first { $0.mentionIDs.isEmpty })
        XCTAssertEqual(DraftField(editing: plain, in: home).mentions, [:])
    }

    func testSendNeedsTextOrAFileAndNothingPreparing() async throws {
        let home = try await home()
        XCTAssertEqual([DraftField(text: "hi").canSend(readyFiles: 0, preparing: false),
                        DraftField(text: "  \n").canSend(readyFiles: 0, preparing: false),
                        DraftField(text: "").canSend(readyFiles: 1, preparing: false),
                        DraftField(text: "hi").canSend(readyFiles: 1, preparing: true),
                        DraftField(text: String(repeating: "a", count: TextLimit.maxBytes + 1)).canSend(readyFiles: 0, preparing: false),
                        DraftField(mode: .edit(MessageEdit(home.timeline("general")[0])), text: "").canSend(readyFiles: 1, preparing: false)],
                       [true, false, true, false, false, false])
    }
}
