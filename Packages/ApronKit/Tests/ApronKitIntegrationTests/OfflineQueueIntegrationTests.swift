@testable import ApronKit
import Foundation
import XCTest

/// What you do while the connection is down waits, and lands once signed in again, against the
/// real Rust server (apron-web #338, #350).
@MainActor
final class OfflineQueueIntegrationTests: XCTestCase {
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

    func testASendAndAReactionQueuedWhileDisconnectedLandAfterReconnecting() async throws {
        let server = try await Aprond.start()
        servers.append(server)
        let ada = try await account(server, "ada@example.com")
        let bob = try await account(server, "bob@example.com")
        try await ada.open("general")
        try await bob.open("general")
        let sent = try await bob.send("react to this", in: "general")
        let target = try XCTUnwrap(sent)
        try await waitFor("ada has bob's message") { ada.store.message(target) != nil }

        await ada.disconnect()
        XCTAssertTrue(ada.queuesWhileAway)
        try ada.post("sent while away", in: "general")
        try await ada.toggleReaction("👍", on: target)
        XCTAssertEqual(ada.outbox.count, 2)
        XCTAssertEqual(ada.shownReactions(on: target)?.map(\.emoji), ["👍"], "shown at once")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertNil(bob.store.reactions(on: target), "nothing went while disconnected")
        XCTAssertFalse(bob.timeline("general").contains { $0.plainText == "sent while away" })

        ada.start()
        try await waitFor("bob sees the message") { bob.timeline("general").contains { $0.plainText == "sent while away" } }
        try await waitFor("bob sees the reaction") { bob.store.reactions(on: target)?.map(\.emoji) == ["👍"] }
        try await waitFor("ada's outbox drained") { ada.outbox.allSatisfy { $0.sentID != nil } }
        XCTAssertEqual(bob.timeline("general").filter { $0.plainText == "sent while away" }.count, 1, "once")
    }
}
