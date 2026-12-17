@testable import ApronKit
import Foundation
import XCTest

/// ServerSession against a deployed server as a guest: the greeting, the guest sign-in, the room
/// list and one page of history. Skips unless `APRON_LIVE_GUEST_URL` is set, so the hermetic suite
/// never reaches the network. A guest signs in from the origin Ladle presents by default.
@MainActor
final class LiveGuestTests: XCTestCase {
    func testAGuestConnectsReadsAndSeesTheServersPush() async throws {
        guard let text = ProcessInfo.processInfo.environment["APRON_LIVE_GUEST_URL"], let url = URL(string: text) else {
            throw XCTSkip("APRON_LIVE_GUEST_URL is unset; this test runs only against a live server")
        }
        let record = ServerRecord(url: url)
        let session = ServerSession(record: record, tokens: InMemoryTokenStore(),
                                    environment: ServerSession.Environment(makeTransport: { WebSocketTransport(url: $0.url, origin: $0.origin) }))
        defer { Task { await session.stop() } }
        session.start()
        try await waitFor("the greeting", timeout: .seconds(20)) { session.status == .signedOut }
        let server = try XCTUnwrap(session.server)
        print("live guest: apron \(server.apron), warning \(server.versionWarning ?? "none"), push \(server.push.map { String(describing: $0) } ?? "none")")
        XCTAssertNil(server.versionWarning)

        guard case .signedIn = try await session.signIn(.guest(name: nil)) else { return XCTFail("the guest sign-in failed") }
        try await waitFor("the room list", timeout: .seconds(20)) { !session.joinedRoomIDs.isEmpty }
        let room = session.joinedRoomIDs.contains("general") ? "general" : try XCTUnwrap(session.joinedRoomIDs.sorted(by: codePointLess).first)
        try await session.open(room)
        try await waitFor("a page of \(room)", timeout: .seconds(20)) { !session.store.messages(in: room).isEmpty }
        print("live guest: \(session.joinedRoomIDs.count) rooms, \(session.store.messages(in: room).count) messages in \(room)")
    }
}
