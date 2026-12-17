@testable import ApronKit
import Foundation
import XCTest

/// Ladle against another Apron 11 server than the one the suite starts, such as the Go reference
/// server: two guests talk live, and a third reads it back from history. Skips unless
/// `APRON_INTEROP_URL` names a server whose guests may post, so the hermetic suite never needs it.
@MainActor
final class InteropTests: XCTestCase {
    func testTwoGuestsTalkLiveAndAThirdReadsItFromHistory() async throws {
        guard let text = ProcessInfo.processInfo.environment["APRON_INTEROP_URL"], let url = URL(string: text) else {
            throw XCTSkip("APRON_INTEROP_URL is unset; this test runs only against a server you start")
        }
        let ada = try await guest(url)
        let bob = try await guest(url)
        XCTAssertNil(ada.server?.versionWarning)
        XCTAssertTrue(ada.mayWrite, "this server's guests may not post")
        try await ada.open("general")
        try await bob.open("general")

        let word = "interop-\(UUID().uuidString.prefix(8))"
        let sentID = try await ada.send(word, in: "general")
        let sent = try XCTUnwrap(sentID)
        try await waitFor("the message, live", timeout: .seconds(10)) { bob.store.message(sent)?.body?["text"]?.stringValue == word }

        try await ada.edit(MessageEdit(try XCTUnwrap(ada.store.message(sent))), text: "\(word) edited", mentions: [])
        try await waitFor("the edit, live", timeout: .seconds(10)) { bob.store.message(sent)?.body?["text"]?.stringValue == "\(word) edited" }

        try await bob.toggleReaction("👍", on: sent)
        try await waitFor("the reaction, live", timeout: .seconds(10)) { ada.store.reactions(on: sent)?.first?.key == "👍" }

        let carol = try await guest(url)
        try await carol.open("general")
        try await waitFor("the message, from history", timeout: .seconds(10)) {
            carol.store.message(sent)?.body?["text"]?.stringValue == "\(word) edited" && carol.store.reactions(on: sent)?.count == 1
        }
        for session in [ada, bob, carol] { await session.stop() }
    }

    private func guest(_ url: URL) async throws -> ServerSession {
        let session = ServerSession(record: ServerRecord(url: url), tokens: InMemoryTokenStore(),
                                    environment: ServerSession.Environment(makeTransport: { WebSocketTransport(url: $0.url, origin: $0.origin) }))
        session.start()
        try await waitFor("the greeting", timeout: .seconds(10)) { session.status == .signedOut }
        let result = try await session.signIn(.guest(name: nil))
        guard case .signedIn = result else { throw GuestRefused(result: "\(result)") }
        try await waitFor("the room list", timeout: .seconds(10)) { session.joinedRoomIDs.contains("general") }
        return session
    }

    private struct GuestRefused: Error { let result: String }
}
