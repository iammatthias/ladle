@testable import ApronKit
import Foundation
import Synchronization
import XCTest

/// A saved record given another address is another server (§3.2.1), as apron-web keeps what it
/// kept for each address: the new address is a new record, and the old one keeps its token,
/// queued actions and kept history, none of which reaches the new one. Nothing changes until
/// `servers.json` says so.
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
        lockDirectory(false)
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

    /// Makes the folder read-only, so `servers.json` can't be replaced, as on a full device.
    private func lockDirectory(_ locked: Bool = true) {
        try? FileManager.default.setAttributes([.posixPermissions: locked ? 0o500 : 0o700], ofItemAtPath: directory.path(percentEncoded: false))
    }

    func testANewAddressIsAnotherRecordAndTheOldOneKeepsWhatItHad() async throws {
        let store = try makeStore()
        let session = try await store.save(moved(store))
        XCTAssertEqual(store.records.map(\.url), [a, b])
        let record = store.records[1]
        XCTAssertNotEqual(record.id, id, "a new address is a new account record")
        XCTAssertNil(record.account)
        XCTAssertTrue(session === store.session(for: record.id))
        XCTAssertEqual(try ServerStore(directory: directory).load().map(\.id), [id, record.id])
        XCTAssertEqual(store.records[0].account?.userID, "ada", "A is as it was")
        XCTAssertEqual(try tokens.token(for: id), "tok-a")
        XCTAssertEqual(store.session(for: id)?.outbox.count, 1, "A's queue still waits for A")
        XCTAssertNotNil(FileHistoryFiles(directory: directory).read(KeptAccount(server: id, userID: "ada")))

        // The same person signs in at B: none of what was queued for A, or kept of A, shows or goes.
        await eventually("greeted at B") { session.status == .signedOut }
        let signIn = Task { try await session.signIn(.token("tok-b")) }
        try await answerSignIn(after: 0)
        _ = try await signIn.value
        try await Task.sleep(for: .milliseconds(200))
        var sent = await sentToB
        XCTAssertEqual(sent.count, 2, "only the auth and the room list: \(sent)")
        XCTAssertFalse(sent.contains { $0.contains("tok-a") || $0.contains("secret from A") })
        XCTAssertEqual(session.outbox, [])
        XCTAssertEqual(session.store.messages(in: "secret"), [])
        XCTAssertEqual(try tokens.token(for: record.id), "tok-b")
        await quit(store)

        let before = madeToB
        let relaunched = try makeStore()
        XCTAssertEqual(relaunched.records.map(\.id), [id, record.id])
        let again = try XCTUnwrap(relaunched.session(for: record.id))
        try await answerSignIn(after: before)
        await eventually("signed in at B again") { again.status == .signedIn }
        try await Task.sleep(for: .milliseconds(200))
        sent = await sentToB
        XCTAssertFalse(sent.contains { $0.contains("tok-a") || $0.contains("secret from A") }, "\(sent)")
        XCTAssertEqual(try tokens.token(for: id), "tok-a", "A keeps its sign-in")
    }

    func testAServerListTheDeviceCannotSaveChangesNothing() async throws {
        let store = try makeStore()
        let atA = try XCTUnwrap(store.session(for: id))
        lockDirectory()
        do {
            _ = try await store.save(moved(store))
            XCTFail("the save says it failed")
        } catch {}
        XCTAssertEqual(store.records.map(\.url), [a])
        XCTAssertEqual(store.sessions.count, 1, "no session for an address the list doesn't hold")
        XCTAssertEqual(madeToB, 0, "B is never reached")

        var renamed = store.records[0]
        renamed.label = "Home"
        do {
            _ = try await store.save(renamed)
            XCTFail("a rename says it failed too")
        } catch {}
        XCTAssertNotEqual(atA.record.label, "Home")
        XCTAssertNotEqual(try ServerStore(directory: directory).load().first?.label, "Home")

        await store.remove(id)
        XCTAssertEqual(store.records.map(\.id), [id], "a removal the list can't save removes nothing")
        XCTAssertNotNil(store.saveError)
        XCTAssertEqual(try tokens.token(for: id), "tok-a")
        XCTAssertTrue(FileManager.default.fileExists(atPath: OutboxFile(directory: directory, id: id).url.path(percentEncoded: false)))
        await quit(store)

        lockDirectory(false)
        let relaunched = try makeStore()
        XCTAssertEqual(relaunched.records.map(\.url), [a])
        XCTAssertEqual(relaunched.session(for: id)?.outbox.count, 1)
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

    func testANewAddressForARecordThatNeverSignedInReplacesItInPlace() async throws {
        let store = try makeStore()
        let fresh = ServerRecord(url: URL(string: "wss://typo.example/ws")!)
        _ = store.add(fresh)
        var form = ConnectForm(record: fresh, mayWrite: true, prefill: nil)
        form.address = b.absoluteString
        let session = try await store.save(form.saved(at: b), replacing: fresh.id)
        let again = try await store.save(form.saved(at: b), replacing: fresh.id)
        XCTAssertTrue(again === session, "and Connect again goes to it")
        XCTAssertEqual(store.records.map(\.url), [a, b], "the typo's entry gives way, where it was")
        XCTAssertNotEqual(store.records[1].id, fresh.id, "still a new record")
        XCTAssertNil(store.session(for: fresh.id))
        XCTAssertTrue(session === store.session(for: store.records[1].id))
        XCTAssertEqual(try ServerStore(directory: directory).load().map(\.url), [a, b])
        var signedIn = ConnectForm(record: store.records[0], mayWrite: true, prefill: nil)
        signedIn.address = "wss://c.example/ws"
        _ = try await store.save(signedIn.saved(at: URL(string: "wss://c.example/ws")!), replacing: id)
        XCTAssertEqual(store.records.map(\.id).first, id, "a record with a sign-in is never replaced")
        XCTAssertEqual(try tokens.token(for: id), "tok-a")
    }

    func testARecordSignedOutKeepingItsHistoryIsNeverTakenForOneThatNeverSignedIn() async throws {
        let store = try makeStore()
        let atA = try XCTUnwrap(store.session(for: id))
        await atA.signOut()
        XCTAssertNil(try tokens.token(for: id))
        XCTAssertNil(store.records[0].account)
        var form = ConnectForm(record: store.records[0], mayWrite: true, prefill: nil)
        form.address = b.absoluteString
        _ = try await store.save(form.saved(at: b), replacing: id)
        XCTAssertEqual(store.records.map(\.url), [a, b], "it signed in once, so it keeps its place and what it kept")
        XCTAssertNotNil(FileHistoryFiles(directory: directory).read(KeptAccount(server: id, userID: "ada")))
        let relaunched = try makeStore()
        XCTAssertEqual(relaunched.records.map(\.url), [a, b])
    }

    func testARecordThatSignedInHereKeepsItsPlaceWhenItsAddressChanges() async throws {
        let store = try makeStore()
        var form = ConnectForm(record: nil, mayWrite: false, prefill: nil)
        form.address = b.absoluteString
        let atB = try await store.save(form.saved(at: b))
        await eventually("greeted") { atB.server != nil && atB.status == .signedOut }
        XCTAssertFalse(atB.record.hasSignedIn)
        let signIn = Task { try await atB.signIn(.token("tok-b")) }
        let socket = try XCTUnwrap(made.list.withLock { $0.last { $0.url == self.b }?.transport })
        await eventually("auth sent") { await socket.sentLog.count >= 2 }
        let frames = await socket.sentLog.map { try! JSONValue(parsing: $0) }
        await socket.deliver(["id": frames[0]["id"]!, "result": ["you": ["user_id": "bea", "name": "Bea"], "token": "tok-b"]])
        await socket.deliver(["id": frames[1]["id"]!, "result": ["joined": []]])
        _ = try await signIn.value
        await atB.signOut()

        let c = URL(string: "wss://c.example/ws")!
        var edit = ConnectForm(record: try XCTUnwrap(store.records.first { $0.id == atB.record.id }), mayWrite: true, prefill: nil)
        edit.address = c.absoluteString
        _ = try await store.save(edit.saved(at: c), replacing: atB.record.id)
        XCTAssertEqual(store.records.map(\.url), [a, b, c], "signing in here, not an account kept from before, is what keeps it")
        XCTAssertEqual(try makeStore().records.map(\.url), [a, b, c])
    }

    func testASetAsideOutboxAloneIsSweptAtTheNextLoad() async throws {
        let orphan = UUID()
        let outbox = OutboxFile(directory: directory, id: orphan)
        try Data("torn".utf8).write(to: outbox.asideURL)
        _ = try makeStore()
        await eventually("swept") { !FileManager.default.fileExists(atPath: outbox.asideURL.path(percentEncoded: false)) }
    }

    func testWhatAnInterruptedRemovalLeftIsSweptAtTheNextLoad() async throws {
        let orphan = UUID()
        let outbox = OutboxFile(directory: directory, id: orphan)
        try Data("{}".utf8).write(to: outbox.url)
        try Data("torn".utf8).write(to: outbox.asideURL)
        try tokens.setToken("tok-gone", for: orphan)
        _ = try makeStore()
        await eventually("swept") {
            !FileManager.default.fileExists(atPath: outbox.url.path(percentEncoded: false))
                && !FileManager.default.fileExists(atPath: outbox.asideURL.path(percentEncoded: false))
                && (try? self.tokens.token(for: orphan)) == nil
        }
        XCTAssertEqual(try tokens.token(for: id), "tok-a")
    }

    func testTheSheetSavesTheNewAddressOnceHoweverOftenItConnects() async throws {
        let store = try makeStore()
        var form = ConnectForm(record: store.records[0], mayWrite: true, prefill: nil)
        form.address = b.absoluteString
        let first = try await store.save(form.saved(at: b))
        let second = try await store.save(form.saved(at: b))
        XCTAssertTrue(first === second, "a second Connect from the same sheet, as the code after Send Code, goes to the record it added")
        XCTAssertEqual(store.records.map(\.url), [a, b])
        XCTAssertEqual(try tokens.token(for: id), "tok-a")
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
    private let refusingReads = Mutex(false)

    /// As a locked Keychain answers anything but "no such item".
    var refusesReads: Bool {
        get { refusingReads.withLock { $0 } }
        set { refusingReads.withLock { $0 = newValue } }
    }

    var refusesDeletes: Bool {
        get { refusing.withLock { $0 } }
        set { refusing.withLock { $0 = newValue } }
    }

    func token(for serverID: UUID) throws -> String? {
        if refusesReads { throw Refused() }
        return try inner.token(for: serverID)
    }

    func setToken(_ token: String?, for serverID: UUID) throws {
        if token == nil, refusesDeletes { throw Refused() }
        try inner.setToken(token, for: serverID)
    }
}
