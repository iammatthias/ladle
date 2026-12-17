@testable import ApronKit
import Foundation
import XCTest

/// `ext:editors` against the real Rust server: a checklist shared with who it mentions is ticked
/// by one of them, and the sender sees who saved it. Skipped while the server's frame doesn't
/// advertise the extension.
@MainActor
final class EditorsIntegrationTests: XCTestCase {
    private var servers: [Aprond] = []
    private var sessions: [ServerSession] = []

    override func tearDown() async throws {
        for session in sessions { await session.stop() }
        for server in servers { server.stop() }
    }

    private func account(_ server: Aprond, _ email: String) async throws -> ServerSession {
        let environment = ServerSession.Environment(makeTransport: { WebSocketTransport(url: $0.url, origin: $0.origin) })
        let session = ServerSession(record: ServerRecord(url: server.url), tokens: InMemoryTokenStore(), environment: environment)
        sessions.append(session)
        session.start()
        try await waitFor("connected") { session.status == .signedOut }
        _ = try await session.signIn(.emailProposal(address: email))
        _ = try await session.signIn(.emailCode(try await server.emailCode(for: email)))
        return session
    }

    func testAMentionedUserTicksASharedChecklistAndTheSenderSeesWhoDid() async throws {
        let server = try await Aprond.start()
        servers.append(server)
        let ada = try await account(server, "ada@example.com")
        guard ada.server?.has("ext:editors") == true else { throw XCTSkip("aprond does not advertise ext:editors yet") }
        let bob = try await account(server, "bob@example.com")
        let bobID = try XCTUnwrap(bob.you?.userID)
        try await ada.open("general")
        try await bob.open("general")
        let id = try await ada.send("Lunch, @\(bobID):\n- [ ] soup", in: "general", mentions: [bobID], sharesText: true)
        let messageID = try XCTUnwrap(id)
        try await waitFor("bob has it") { bob.store.message(messageID) != nil }
        let shared = try XCTUnwrap(bob.store.message(messageID))
        XCTAssertTrue(bob.mayCheckTasks(shared))
        let saved = try await bob.toggleTask(in: shared, line: 1, done: true)
        XCTAssertTrue(saved)
        try await waitFor("ada sees bob's tick") { ada.store.message(messageID)?.body?["text"]?.stringValue == "Lunch, @\(bobID):\n- [x] soup" }
        let ticked = try XCTUnwrap(ada.store.message(messageID))
        XCTAssertEqual(ada.editedBy(ticked), bobID)
        XCTAssertEqual(ticked.mentionIDs, [bobID], "the server kept the rest")
    }
}
