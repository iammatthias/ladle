@testable import ApronKit
import XCTest

/// `ext:command_list` (shazow/apron 63b1bd8), and what the composer offers from it, after
/// apron-web's command tests (#298).
final class CommandListTests: XCTestCase {
    /// The spec's example result.
    static let example: JSONValue = ["commands": [
        ["name": "approve", "group": "member", "description": "Approve the agent's request that you reply to", "uses": ["room_id", "reply_to"], "requires": ["reply_to"]],
        ["name": "avatar", "group": "member", "description": "Set your avatar from one attached image", "uses": ["body.embeds"], "requires": ["body.embeds"]],
        ["name": "embed-terminal", "group": "all", "description": "Get a link to stream a terminal into this room, such as a build", "hint": "[<title>]",
         "uses": ["room_id", "reply_to"], "requires": ["room_id"]],
        ["name": "emoji add", "group": "role", "description": "Add a custom emoji, or replace its image, from one attached image", "hint": ":<name>:",
         "uses": ["body.embeds"], "requires": ["body.embeds"]],
        ["name": "emoji remove", "group": "role", "description": "Remove a custom emoji", "hint": ":<name>:"],
        ["name": "help", "group": "all", "description": "List the commands that you can use"],
        ["name": "kick", "group": "admin", "description": "Remove a user from this room", "hint": "@user [<reason>]",
         "uses": ["room_id", "body.mentions"], "requires": ["room_id", "body.mentions"]],
        ["name": "server", "group": "admin", "description": "Show this server's title, description, and avatar"],
        ["name": "server avatar", "group": "admin", "description": "Set this server's avatar from one attached image, or clear it without one", "uses": ["body.embeds"]],
        ["name": "server title", "group": "admin", "description": "Set this server's title, or clear it", "hint": "[<text>]"],
    ]]

    private var commands: [ServerCommand] { CommandList.commands(in: Self.example) ?? [] }

    func testTheExampleReadsInTheServersOrderWithItsFieldsAndLabels() throws {
        XCTAssertEqual(commands.map(\.name), ["approve", "avatar", "embed-terminal", "emoji add", "emoji remove", "help", "kick", "server", "server avatar", "server title"])
        let kick = try XCTUnwrap(commands.first { $0.name == "kick" })
        XCTAssertEqual(kick.usage, "/kick @user [<reason>]")
        XCTAssertEqual(kick.group, .admin)
        XCTAssertEqual(kick.requiredLabel, "Required: mention", "room_id is never named: every command goes with its room")
        XCTAssertTrue(kick.actsInRoom)
        XCTAssertEqual(commands.first { $0.name == "approve" }?.requiredLabel, "Required: reply")
        XCTAssertEqual(commands.first { $0.name == "server avatar" }?.requiredLabel, nil, "a field only in uses gets no label")
    }

    func testANamesOnlyResultAndOneWithoutCommandsArray() {
        XCTAssertEqual(CommandList.commands(in: ["commands": [["name": "help"], ["name": "kick"]]])?.map(\.usage), ["/help", "/kick"])
        XCTAssertNil(CommandList.commands(in: ["commands": "help"]))
    }

    func testEntriesThatBreakTheRulesAreLeftOutAndUnknownFieldsIgnored() {
        let read = CommandList.commands(in: ["commands": [
            ["name": "help"], ["name": "help", "description": "again"], ["name": "/kick"], ["description": "no name"], ["name": 3],
            ["name": "two  spaces"], ["name": "ok", "uses": ["room_id", "body.color", 7], "requires": ["reply_to"], "group": "wizards", "hint": 5,
                                      "description": "Line\u{202E} one\nline two"],
        ]])
        XCTAssertEqual(read?.map(\.name), ["help", "ok"])
        let ok = read?.last
        XCTAssertEqual(ok?.uses, [.roomID, .replyTo], "a field in requires counts in uses too")
        XCTAssertNil(ok?.group)
        XCTAssertNil(ok?.hint)
        XCTAssertEqual(ok?.description, "Line one line two", "no bidi overrides, control characters as spaces")
    }

    func testOneWordTypedListsEachFirstWordOnceWithItsForms() {
        let rows = CommandOffer.rows("e", commands: commands, replying: false, files: false)
        XCTAssertEqual(rows.map(\.command.name), ["embed-terminal", "emoji"])
        XCTAssertEqual(rows.last?.forms, ["add", "remove"])
        let server = CommandOffer.rows("se", commands: commands, replying: false, files: false)
        XCTAssertEqual(server.map(\.command.name), ["server"])
        XCTAssertEqual(server.first?.command.description, "Show this server's title, description, and avatar", "a first word that is a command shows that one")
        XCTAssertEqual(CommandOffer.rows("Ki", commands: commands, replying: false, files: false), [], "names are case-sensitive")
    }

    func testAWordAndASpaceListTheCommandAndItsFormsThenTheNextWordNarrows() {
        XCTAssertEqual(CommandOffer.rows("server ", commands: commands, replying: false, files: false).map(\.command.name), ["server", "server avatar", "server title"])
        XCTAssertEqual(CommandOffer.rows("server t", commands: commands, replying: false, files: false).map(\.command.name), ["server title"])
        XCTAssertEqual(CommandOffer.rows("server title ", commands: commands, replying: false, files: false), [], "nothing left to complete: the card shows")
        XCTAssertEqual(CommandOffer.rows("kick ", commands: commands, replying: false, files: false), [])
    }

    func testAReplyOnlyCommandShowsWhileReplyingAndReplyOrFileUsersComeFirst() {
        XCTAssertFalse(CommandOffer.rows("", commands: commands, replying: false, files: false).map(\.command.name).contains("approve"))
        XCTAssertEqual(CommandOffer.rows("", commands: commands, replying: true, files: false).prefix(2).map(\.command.name), ["approve", "embed-terminal"])
        XCTAssertEqual(CommandOffer.rows("", commands: commands, replying: false, files: true).prefix(3).map(\.command.name), ["avatar", "emoji", "server"])
    }

    func testTheNamedCommandIsTheLongestNameWhoseWordsStartTheDraft() {
        XCTAssertEqual(CommandOffer.named(in: "/server title Home", commands: commands)?.name, "server title")
        XCTAssertEqual(CommandOffer.named(in: "/server", commands: commands)?.name, "server")
        XCTAssertEqual(CommandOffer.named(in: "/kick @bob spam", commands: commands)?.name, "kick")
        XCTAssertNil(CommandOffer.named(in: "/serverx", commands: commands))
        XCTAssertNil(CommandOffer.named(in: "/Kick @bob", commands: commands))
        XCTAssertNil(CommandOffer.named(in: "//kick", commands: commands))
    }

    func testAListedNameIsTheServersAndOtherWordsStayLadles() {
        let listed = [ServerCommand(name: "kick"), ServerCommand(name: "topic clear")]
        func action(_ text: String) -> ComposerAction { ComposerAction(text, command: true, rooms: true, listed: listed) }
        XCTAssertEqual(action("/kick @bob"), .command("/kick @bob"))
        XCTAssertEqual(action("/topic clear"), .command("/topic clear"))
        XCTAssertEqual(action("/topic Ship it"), .topic("Ship it"))
    }

    func testTheReferenceGroupsWidestFirstThenOtherThenLadlesOwnWithReplacedOnesMarked() {
        let own = [ServerCommand(name: "nick", isOwn: true), ServerCommand(name: "kick", isOwn: true)]
        let reference = CommandReference(server: commands + [ServerCommand(name: "ping")], own: own)
        XCTAssertEqual(reference.sections.map(\.heading), ["Everyone", "Members", "Roles", "Admins", "Other", "Built into the client"])
        XCTAssertEqual(reference.sections[0].entries.map(\.command.name), ["embed-terminal", "help"])
        XCTAssertEqual(reference.sections.last?.entries.map(\.replaced), [false, true], "the server's /kick takes the place of Ladle's")
        XCTAssertEqual(CommandReference(server: [ServerCommand(name: "ping")], own: []).sections.map(\.heading), ["Server"], "none in a group: Server")
        XCTAssertEqual(CommandReference(server: [ServerCommand(name: "kick")], own: own, listed: false).sections.last?.entries.map(\.replaced), [false, false],
                       "a list read from /help replaces nothing")
    }
}
