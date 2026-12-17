@testable import ApronKit
import Foundation
import XCTest

/// What a room's pane shows while the connection is away: what this device holds, never
/// placeholders, or that nothing is held yet (apron-web #350).
@MainActor
final class ReadingAwayTests: ScriptedSessionCase {
    func testAwayThePaneShowsWhatIsHeldAndARoomNeverLoadedSaysWhenItLoads() async throws {
        let socket = queueTransport(capabilities: ["history", "rooms"])
        session.start()
        try await signIn(socket)
        let open = Task { try await session.open("general") }
        _ = await sent(socket, count: 3)
        await socket.deliver(["id": "c3", "result": ["messages": [
            ["message_id": "100", "log_id": "100", "room_id": "general", "from": ["user_id": "bo", "name": "Bo"], "body": ["text": "hi"]],
        ], "more": false, "latest_log_id": "100", "history_log_id": "100"]])
        _ = await sent(socket, count: 4)
        await socket.deliver(["id": "c4", "result": ["not_joined": []]])
        try await open.value
        XCTAssertEqual(session.paneStandIn("random", readingLocally: false), .loading, "signed in, a room not loaded yet loads")
        XCTAssertFalse(session.isAway)

        await socket.dropFromServer()
        await eventually("away") { session.isAway }
        XCTAssertNil(session.paneStandIn("general", readingLocally: true))
        XCTAssertEqual(session.timeline("general").map(\.plainText), ["hi"])
        XCTAssertEqual(session.paneStandIn("random", readingLocally: true), .unavailable(title: "Not available yet", detail: "Loads once reconnected"))

        session.networkChanged(available: false)
        XCTAssertTrue(session.isOffline)
        XCTAssertEqual(session.paneLoadingInput("general"), PaneLoading.Input(reconnecting: true, away: true, offline: true))
        XCTAssertEqual(session.paneStandIn("random", readingLocally: true),
                       .unavailable(title: "Not available offline", detail: "Loads once you’re back online"))
    }
}
