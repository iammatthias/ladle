@testable import ApronKit
import Foundation
import Synchronization
import XCTest

/// A saved record moved to another address is another server (§3.2.1): nothing the old address
/// gave it, its token, queued actions or kept history, reaches the new one, even when the old
/// token can't be deleted or the app stops between the steps of the move.
@MainActor
final class AddressChangeTests: XCTestCase {
    private let a = URL(string: "wss://a.example/ws")!
    private let b = URL(string: "wss://b.example/ws")!
    private let id = UUID(uuidString: "6C61646C-0000-4000-8000-0000000000B1")!
    private var directory: URL!
    private var tokens: RefusingTokenStore!
    private var stores: [SessionStore] = []
    /// Every transport made, with the address it was made for. Only `b` answers.
    private let made = Made()

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "address-change-\(UUID().uuidString)")
        tokens = RefusingTokenStore()
        let saved = ServerRecord(id: id, url: a, account: .init(userID: "ada", name: "Ada", scheme: "token"))
        try ServerStore(directory: directory).save([saved])
        try plantWhatAKept()
    }

    override func tearDown() async throws {
        for store in stores { for record in store.records { await store.session(for: record.id)?.stop() } }
        try? FileManager.default.removeItem(at: directory)
    }

    /// A's token, a message queued for A as `ada`, and A's history of `ada`, under A's record id.
    private func plantWhatAKept() throws {
        try tokens.setToken("tok-a", for: id)
        let outbox = OutboxFile(directory: directory, id: id).url
        try FileManager.default.createDirectory(at: outbox.deletingLastPathComponent(), withIntermediateDirectories: true)
        let queued: JSONValue = ["actions": [["id": "q-1", "request_id": "q-1", "queued_at": .number(String(Date().timeIntervalSince1970)),
                                              "user_id": "ada", "kind": "message", "room_id": "general", "text": "secret from A",
                                              "mentions": [], "links": []]]]
        try queued.serializedData().write(to: outbox)
        let ms = { (daysAgo: Double) in String(Int64((Date().timeIntervalSince1970 - daysAgo * 86_400) * 1000)) }
        let lines: [JSONValue] = [
            ["apron_archive": 1, "you": ["user_id": "ada"], "ladle_kept": ["rooms": ["secret": [
                "checkpoint": .string(ms(1)), "older": false, "start": .string(ms(2)),
                "caught_up_at": .number(String(Int64(Date().timeIntervalSince1970 * 1000))),
            ]]]],
            ["joined": [["room_id": "secret"]]],
            ["messages": [["message_id": .string(ms(1)), "log_id": .string(ms(1)), "room_id": "secret", "from": ["user_id": "bob"],
                           "body": ["text": "A's history"]]]],
        ]
        try FileHistoryFiles(directory: directory).write(Data(lines.map { $0.serialized() }.joined(separator: "\n").utf8),
                                                        for: KeptAccount(server: id, userID: "ada"))
    }

    private func makeStore() throws -> SessionStore {
        let counter = Mutex(0)
        let environment = ServerSession.Environment(makeTransport: { [made, b] record in
            let transport = FakeTransport()
            if record.url == b { Task { await transport.deliver(ServerSessionTests.greeting) } }
            made.list.withLock { $0.append((record.url, transport)) }
            return transport
        }, makeRequestID: { counter.withLock { $0 += 1; return "c\($0)" } })
        let store = SessionStore(serverStore: ServerStore(directory: directory), tokens: tokens, environment: environment)
        try store.load()
        stores.append(store)
        return store
    }

    /// The app stops: every session closes, nothing more is written.
    private func quit(_ store: SessionStore) async {
        for record in store.records { await store.session(for: record.id)?.stop() }
    }

    private var sentToB: [String] {
        get async {
            var sent: [String] = []
            for transport in made.list.withLock({ $0.filter { $0.url == b }.map(\.transport) }) { sent += await transport.sentLog }
            return sent
        }
    }

    private func moved(_ store: SessionStore) -> ServerRecord {
        var record = store.records[0]
        record.url = b
        return record
    }

    private var madeToB: Int { made.list.withLock { $0.count { $0.url == b } } }

    /// Answers the `auth` and `room_list` as `ada` on the transport to `b` made after `count` others.
    private func answerSignIn(after count: Int) async throws {
        await eventually("connected to B") { madeToB > count }
        let socket = try XCTUnwrap(made.list.withLock { $0.filter { $0.url == b }[count].transport })
        await eventually("auth and room_list sent") { await socket.sentLog.count >= 2 }
        let sent = await socket.sentLog
        await socket.deliver(["id": try XCTUnwrap(JSONValue(parsing: sent[0])["id"]), "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        await socket.deliver(["id": try XCTUnwrap(JSONValue(parsing: sent[1])["id"]), "result": ["joined": []]])
    }

    func testAMoveWhoseOldTokenCannotBeDeletedChangesNothing() async throws {
        let store = try makeStore()
        let atA = try XCTUnwrap(store.session(for: id))
        await eventually("connecting to A") { made.list.withLock { !$0.isEmpty } }
        tokens.refusesDeletes = true
        let failed: Bool
        do { _ = try await store.save(moved(store)); failed = false } catch { failed = true }
        XCTAssertTrue(failed, "the move says it failed")
        XCTAssertEqual(store.records.map(\.url), [a])
        XCTAssertEqual(try ServerStore(directory: directory).load().map(\.url), [a], "servers.json still names A")
        XCTAssertEqual(try tokens.token(for: id), "tok-a")
        XCTAssertTrue(store.session(for: id) === atA, "A's session goes on")
        XCTAssertEqual(atA.status, .connecting)
        XCTAssertEqual(atA.outbox.count, 1, "A's queue still waits for A")
        await quit(store)

        let relaunched = try makeStore()
        XCTAssertEqual(relaunched.records.map(\.url), [a])
        try await Task.sleep(for: .milliseconds(200))
        let sent = await sentToB
        XCTAssertFalse(sent.contains { $0.contains("tok-a") }, "A's token never goes to B (§3.2.1): \(sent)")
    }

    func testAMovedRecordStartsOverAndNothingAKeptReachesB() async throws {
        let store = try makeStore()
        let session = try await store.save(moved(store))
        let record = try XCTUnwrap(store.records.first)
        XCTAssertEqual(store.records.count, 1)
        XCTAssertNotEqual(record.id, id, "a new address is a new account record")
        XCTAssertEqual(record.url, b)
        XCTAssertNil(record.account)
        XCTAssertTrue(session === store.session(for: record.id))
        XCTAssertNil(store.session(for: id))
        XCTAssertEqual(try ServerStore(directory: directory).load().map(\.id), [record.id])
        XCTAssertNil(try tokens.token(for: id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: OutboxFile(directory: directory, id: id).url.path(percentEncoded: false)))
        XCTAssertNil(FileHistoryFiles(directory: directory).read(KeptAccount(server: id, userID: "ada")))

        // The same person signs in at B: none of what was queued for A, or kept of A, shows or goes.
        await eventually("greeted at B") { session.status == .signedOut }
        let signIn = Task { try await session.signIn(.token("tok-b")) }
        try await answerSignIn(after: 0)
        _ = try await signIn.value
        try await Task.sleep(for: .milliseconds(200))
        var sent = await sentToB
        XCTAssertEqual(sent.count, 2, "only the auth and the room list: \(sent)")
        XCTAssertFalse(sent.contains { $0.contains("secret from A") })
        XCTAssertEqual(session.outbox, [])
        XCTAssertEqual(session.store.messages(in: "secret"), [])
        XCTAssertEqual(try tokens.token(for: record.id), "tok-b")
        await quit(store)

        // The app stopped after servers.json was written but before A's things were deleted.
        try plantWhatAKept()
        let before = madeToB
        let relaunched = try makeStore()
        XCTAssertEqual(relaunched.records.map(\.id), [record.id])
        let again = try XCTUnwrap(relaunched.session(for: record.id))
        try await answerSignIn(after: before)
        await eventually("signed in at B again") { again.status == .signedIn }
        try await Task.sleep(for: .milliseconds(200))
        sent = await sentToB
        XCTAssertFalse(sent.contains { $0.contains("tok-a") }, "A's token never goes to B: \(sent)")
        XCTAssertFalse(sent.contains { $0.contains("secret from A") })
        XCTAssertEqual(again.outbox, [])
        XCTAssertEqual(again.store.messages(in: "secret"), [])
        await eventually("what the old record left is swept at load") {
            !FileManager.default.fileExists(atPath: OutboxFile(directory: self.directory, id: self.id).url.path(percentEncoded: false))
                && FileHistoryFiles(directory: self.directory).read(KeptAccount(server: self.id, userID: "ada")) == nil
                && (try? self.tokens.token(for: self.id)) == nil
        }
    }

    func testANewNameOrOriginKeepsTheRecordItsTokenAndWhatItKept() async throws {
        let store = try makeStore()
        var edited = store.records[0]
        edited.label = "Home"
        edited.origin = "https://chat.a.example"
        let session = try await store.save(edited)
        XCTAssertTrue(session === store.session(for: id))
        XCTAssertEqual(store.records.map(\.id), [id])
        XCTAssertEqual(session.record.label, "Home")
        XCTAssertEqual(session.record.origin, "https://chat.a.example")
        XCTAssertEqual(session.record.account?.userID, "ada")
        XCTAssertEqual(try tokens.token(for: id), "tok-a")
        XCTAssertEqual(session.outbox.count, 1, "A's queue still waits for A")
        XCTAssertNotNil(FileHistoryFiles(directory: directory).read(KeptAccount(server: id, userID: "ada")))
    }

    func testSavingTheSheetsOldCopyAgainKeepsTheMovedRecord() async throws {
        let store = try makeStore()
        let stale = moved(store)
        let first = try await store.save(stale)
        let second = try await store.save(stale)
        XCTAssertTrue(first === second, "a second Connect from the same sheet goes to the moved record")
        XCTAssertEqual(store.records.count, 1)
        XCTAssertFalse(store.records.contains { $0.id == id }, "the old id never comes back at B")
        XCTAssertNil(try tokens.token(for: id))
    }
}

final class Made: Sendable {
    let list = Mutex<[(url: URL, transport: FakeTransport)]>([])
}

/// An in-memory token store whose deletes can be made to fail, as a Keychain's can.
final class RefusingTokenStore: TokenStore {
    struct Refused: Error {}
    private let inner = InMemoryTokenStore()
    private let refusing = Mutex(false)

    var refusesDeletes: Bool {
        get { refusing.withLock { $0 } }
        set { refusing.withLock { $0 = newValue } }
    }

    func token(for serverID: UUID) throws -> String? { try inner.token(for: serverID) }

    func setToken(_ token: String?, for serverID: UUID) throws {
        if token == nil, refusesDeletes { throw Refused() }
        try inner.setToken(token, for: serverID)
    }
}
