import XCTest
@testable import ApronKit

/// A mention of someone who isn't a member of the room is greyed in the timeline, as apron-web
/// #318: by membership now, never you, a system identity or a guest, and no one while the member
/// list is truncated.
final class AbsentMentionsTests: ScriptedSessionCase {
    private var socket: FakeTransport!

    /// Signed in as Ada in `general` with `members` (and `member_count` as given), each member's
    /// object also in `users`.
    private func signIn(members: [JSONValue], count: Int? = nil, users extra: [JSONValue] = []) async throws {
        socket = queueTransport(capabilities: ["history", "rooms"])
        session.start()
        await eventually("signed out") { session.status == .signedOut }
        let signIn = Task { try await session.signIn(.guest(name: nil)) }
        _ = await sent(socket, count: 2)
        var room: [String: JSONValue] = ["room_id": "general", "log_id": "100", "title": "General", "latest_log_id": "100", "members": .array(members)]
        if let count { room["member_count"] = .number(String(count)) }
        await socket.deliver(["id": "c1", "result": ["you": ["user_id": "ada", "name": "Ada"], "token": "t1"]])
        await socket.deliver(["id": "c2", "result": ["joined": [.object(room)], "users": .array(members + extra)]])
        _ = try await signIn.value
        await eventually("listed") { session.store.members(of: "general") != nil }
    }

    /// Bob's message in `general` mentioning `mentions`, its text naming each by `@user_id`.
    private func post(_ mentions: [String]) async throws -> MessageSnapshot {
        let text = mentions.map { "@" + $0 }.joined(separator: " ")
        await socket.deliver(["method": "message", "params": [
            "message_id": "200", "log_id": "200", "room_id": "general", "from": ["user_id": "bob"],
            "body": ["text": .string(text), "mentions": .array(mentions.map(JSONValue.string))],
        ]])
        await eventually("posted") { session.store.messages(in: "general").count == 1 }
        return try XCTUnwrap(session.store.messages(in: "general").first)
    }

    /// Each chip as written, then "grey" where it is greyed.
    private func chips(_ row: MessageRowModel) -> [String] {
        let text = MessageBlock.flattened(row.blocks)
        return text.runs.compactMap { run in
            run[MentionKey.self].map { String(text[run.range].characters) + ($0.isAbsent ? " grey" : "") }
        }
    }

    private func spokenText(_ row: MessageRowModel) -> String {
        row.spoken(reminderDue: nil, now: .now).components(separatedBy: ", ").dropFirst().dropLast().joined(separator: ", ")
    }

    func testAMentionOfSomeoneNotInTheRoomIsGreyedUntilTheyJoin() async throws {
        try await signIn(members: [["user_id": "ada"], ["user_id": "bob"]], users: [["user_id": "grace", "name": "Grace"]])
        let message = try await post(["grace", "bob"])
        XCTAssertEqual(chips(MessageRowModel(message, in: session)), ["@grace grey", "@bob"])
        XCTAssertEqual(spokenText(MessageRowModel(message, in: session)), "@grace, not in this room @bob")

        await socket.deliver(["method": "room_update", "params": ["memberships": [
            ["log_id": "201", "room_id": "general", "members": [["user": ["user_id": "grace"], "joined": true]]],
        ]]])
        await eventually("joined") { session.store.members(of: "general")?.count == 3 }
        XCTAssertEqual(chips(MessageRowModel(message, in: session)), ["@grace", "@bob"], "the grey follows membership now")
    }

    func testYouSystemIdentitiesAndGuestsAreNeverGreyed() async throws {
        try await signIn(members: [["user_id": "bob"]], users: [["user_id": "eve", "name": "Eve", "roles": ["guest"]]])
        let message = try await post(["ada", "~server", "guest_7", "eve", "carol"])
        XCTAssertEqual(chips(MessageRowModel(message, in: session)), ["@ada", "@~server", "@guest_7", "@eve", "@carol grey"])
    }

    func testNoOneIsGreyedWhileTheMemberListIsTruncated() async throws {
        try await signIn(members: [["user_id": "ada"], ["user_id": "bob"]], count: 40)
        let message = try await post(["carol"])
        XCTAssertEqual(chips(MessageRowModel(message, in: session)), ["@carol"])
    }

    func testAMentionByAMembersEarlierUserIDCountsAsThem() async throws {
        try await signIn(members: [["user_id": "ada"], ["user_id": "bob"], ["user_id": "grace", "name": "Grace"]])
        await socket.deliver(["method": "user", "params": ["old": ["user_id": "gracie"], "new": ["user_id": "grace", "name": "Grace"]]])
        await eventually("renamed") { session.users.current("gracie") == "grace" }
        let message = try await post(["gracie", "carol"])
        XCTAssertEqual(chips(MessageRowModel(message, in: session)).map { $0.hasSuffix(" grey") }, [false, true])
    }
}
