@testable import ApronKit
import Foundation
import XCTest

/// What the composer puts on the wire, against the real Rust server: typing (§4.6).
@MainActor
final class ComposerIntegrationTests: XCTestCase {
    private var servers: [Aprond] = []
    private var sessions: [ServerSession] = []

    override func tearDown() async throws {
        for session in sessions { await session.stop() }
        for server in servers { server.stop() }
    }

    private func startServer() async throws -> Aprond {
        let server = try await Aprond.start()
        servers.append(server)
        return server
    }

    private func session(_ server: Aprond, fetchLinkSite: @escaping DraftLinkPreviews.Fetch = { _, _ in throw URLError(.cancelled) }) async throws -> ServerSession {
        let environment = ServerSession.Environment(makeTransport: { WebSocketTransport(url: $0.url, origin: $0.origin) }, fetchLinkSite: fetchLinkSite)
        let session = ServerSession(record: ServerRecord(url: server.url), tokens: InMemoryTokenStore(), environment: environment)
        sessions.append(session)
        session.start()
        try await waitFor("connected") { session.status == .signedOut }
        return session
    }

    private func account(_ server: Aprond, _ email: String,
                         fetchLinkSite: @escaping DraftLinkPreviews.Fetch = { _, _ in throw URLError(.cancelled) }) async throws -> ServerSession {
        let session = try await session(server, fetchLinkSite: fetchLinkSite)
        _ = try await session.signIn(.emailProposal(address: email))
        _ = try await session.signIn(.emailCode(try await server.emailCode(for: email)))
        return session
    }

    func testOneAccountTypingShowsForAnotherUntilItsMessage() async throws {
        let server = try await startServer()
        let ada = try await account(server, "ada@example.com")
        let bob = try await account(server, "bob@example.com")
        try await bob.open("general")
        let adaID = try XCTUnwrap(ada.you?.userID)

        ada.composerChanged("h", in: "general")
        try await waitFor("bob sees ada typing") { bob.typing["general"]?.map(\.user.userID) == [adaID] }
        XCTAssertEqual(ada.typing, [:], "your own typing never shows, even relayed to your other devices")

        try ada.post("hello", in: "general")
        try await waitFor("ada's message ends it") { bob.typing["general"] == nil }
        XCTAssertEqual(bob.timeline("general").last?.plainText, "hello")
    }

    func testTheDraftsLinkPreviewsGoOutAsLinkEmbedsWhoseTextTheServerKeeps() async throws {
        let server = try await startServer()
        let pull: JSONValue = ["title": "Remove the Go server", "state": "closed", "user": ["login": "shazow"],
                               "body": "Now in its own repo.", "pull_request": ["merged_at": "2026-09-01T00:00:00Z"]]
        let ada = try await account(server, "ada@example.com") { url, _ in
            guard url.host() == "api.github.com" else { throw URLError(.notConnectedToInternet) }
            return DraftLinkPreviews.Response(status: 200, body: pull.serializedData())
        }
        let bob = try await account(server, "bob@example.com")
        try await bob.open("general")

        let text = "See https://github.com/shazow/apron/pull/60/files, https://en.wikipedia.org/wiki/Mercury_(planet) and https://youtu.be/dQw4w9WgXcQ"
        await ada.linkPreviews.prefetch(text)
        try await ada.submit(ComposerDraft(field: DraftField(text: text), dismissedPreviews: ["https://www.youtube.com/watch?v=dQw4w9WgXcQ"]), in: "general")

        try await waitFor("bob has it") { bob.timeline("general").last?.plainText == text }
        let embeds = try XCTUnwrap(bob.timeline("general").last).embedList
        XCTAssertEqual(embeds.map(\.kind), ["link", "link"], "the dismissed YouTube preview stays off")
        XCTAssertEqual(embeds.map(\.url?.absoluteString), ["https://github.com/shazow/apron/pull/60", "https://en.wikipedia.org/wiki/Mercury_(planet)"])
        XCTAssertEqual(embeds.map(\.og), [
            OpenGraph(siteName: "GitHub · shazow/apron", title: "Remove the Go server", description: "Pull request #60 · Merged · by shazow — Now in its own repo."),
            OpenGraph(siteName: "Wikipedia", title: "Mercury (planet)"),
        ], "the broadcast keeps the sender's title, description and site name")
        XCTAssertNil(bob.timeline("general").last?.unfurlURL, "a reader's device fetches nothing for a link the sender described")
    }

    func testARoleMentionListsEveryOtherHolderAndOnlyThoseListedAreMentioned() async throws {
        let server = try await startServer()
        let admin = try await session(server)
        try await admin.signIn(.token(server.adminToken))
        let ada = try await account(server, "ada@example.com")
        let bob = try await account(server, "bob@example.com")
        let carol = try await account(server, "carol@example.com")
        let adaID = try XCTUnwrap(ada.you?.userID), bobID = try XCTUnwrap(bob.you?.userID), carolID = try XCTUnwrap(carol.you?.userID)
        for id in [adaID, bobID, carolID] { try await admin.send("/role \(id) cooks", in: "general") }
        try await carol.open("general")
        try await ada.open("general")
        try await waitFor("carol sees who holds cooks") {
            carol.mentionableRoles(in: "general").first { $0.role == "cooks" }.map { Set($0.members) } == [adaID, bobID]
        }
        let holders = try XCTUnwrap(carol.mentionableRoles(in: "general").first { $0.role == "cooks" }?.members)

        var field = DraftField(text: "@&co")
        guard case .mentions(let found) = carol.suggestions(for: field, in: "general"), case .role(let role) = found.first else {
            return XCTFail("@&co lists the role")
        }
        field.insert(role: role.role)
        field.text += "can someone look"
        try await carol.submit(ComposerDraft(field: field), in: "general")

        try await waitFor("ada has it") { ada.timeline("general").last?.plainText == "@&cooks can someone look" }
        let message = try XCTUnwrap(ada.timeline("general").last)
        XCTAssertEqual(message.mentionIDs, holders, "every holder but the sender, in the room's order")
        XCTAssertEqual(ada.mentionCount(in: "general"), 1)
        XCTAssertEqual(carol.mentionCount(in: "general"), 0, "the sender holds the role and is never listed")

        let dan = try await account(server, "dan@example.com")
        let danID = try XCTUnwrap(dan.you?.userID)
        try await admin.send("/role \(danID) cooks", in: "general")
        try await dan.open("general")
        try await waitFor("dan has the message") { dan.timeline("general").last?.messageID == message.messageID }
        XCTAssertEqual(dan.mentionCount(in: "general"), 0, "holding the role later does not make it a mention")
    }
}
