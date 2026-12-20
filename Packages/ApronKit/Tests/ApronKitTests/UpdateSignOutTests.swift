@testable import ApronKit
import Foundation
import Synchronization
import XCTest

/// Build 278, the one on TestFlight, kept a record's id, and so its Keychain token, when its
/// address was edited, and its next connection presented that token at the new address. Nothing
/// it saved says which records were edited, so on update every record of its holding a token
/// signs in again; one without a token has nothing to send and is left as it was.
@MainActor
final class UpdateSignOutTests: XCTestCase {
    /// `servers.json` as 9331c4d (build 278) wrote it: `ConnectForm.saved(at:)` after Ada's
    /// record at a.example.org had its address edited to b.example.org, then `ServerStore.save`
    /// with a guest's record and a record never signed in.
    private let buildTwoSeventyEight = """
    [
      {
        "account" : {
          "added" : [

          ],
          "name" : "Ada",
          "scheme" : "token",
          "userID" : "ada"
        },
        "id" : "00000000-0000-0000-0000-0000000000A1",
        "label" : "a.example.org",
        "origin" : "https:\\/\\/b.example.org",
        "url" : "wss:\\/\\/b.example.org\\/ws"
      },
      {
        "account" : {
          "added" : [

          ],
          "scheme" : "guest",
          "userID" : "g1"
        },
        "id" : "00000000-0000-0000-0000-0000000000A2",
        "label" : "Home",
        "origin" : "https:\\/\\/c.example.org",
        "url" : "wss:\\/\\/c.example.org\\/ws"
      },
      {
        "id" : "00000000-0000-0000-0000-0000000000A3",
        "label" : "d.example.org",
        "origin" : "https:\\/\\/d.example.org",
        "url" : "wss:\\/\\/d.example.org\\/ws"
      }
    ]
    """
    private let moved = UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!
    private let guest = UUID(uuidString: "00000000-0000-0000-0000-0000000000A2")!
    private let never = UUID(uuidString: "00000000-0000-0000-0000-0000000000A3")!
    private var directory: URL!
    /// The Keychain as 278 left it: one item per record id, the token as its data.
    private var tokens: RefusingTokenStore!
    private var stores: [SessionStore] = []
    private let made = Made()

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "update-sign-out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(buildTwoSeventyEight.utf8).write(to: directory.appending(path: "servers.json"))
        tokens = RefusingTokenStore()
        try tokens.setToken("tok-from-a", for: moved)
        try tokens.setToken("tok-guest", for: guest)
    }

    override func tearDown() async throws {
        for store in stores { for record in store.records { await store.session(for: record.id)?.stop() } }
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeStore() throws -> SessionStore {
        let counter = Mutex(0)
        let environment = ServerSession.Environment(makeTransport: { [made] record in
            let transport = FakeTransport()
            Task { await transport.deliver(["method": "server", "params": ["apron": 11, "auth": ["email", "token", "guest"],
                                                                            "capabilities": ["history", "rooms", "activity"]]]) }
            made.list.withLock { $0.append((record.url, transport)) }
            return transport
        }, makeRequestID: { counter.withLock { $0 += 1; return "c\($0)" } })
        let store = SessionStore(serverStore: ServerStore(directory: directory), tokens: tokens, environment: environment)
        try store.load()
        stores.append(store)
        return store
    }

    private func sent(to host: String) async -> [String] {
        var sent: [String] = []
        for transport in made.list.withLock({ $0.filter { $0.url.host() == host }.map(\.transport) }) { sent += await transport.sentLog }
        return sent
    }

    func testEveryRecordWithATokenSignsInAgainAndSaysWhy() async throws {
        let store = try makeStore()
        XCTAssertNil(try tokens.token(for: moved), "a token 278 may have carried from another address is deleted")
        XCTAssertNil(try tokens.token(for: guest), "a guest's too, which can't sign back in: the owner's choice")
        XCTAssertEqual(store.records.map(\.credential), [.signInAgain, .signInAgain, .fromURL])
        XCTAssertEqual(try ServerStore(directory: directory).load().map(\.credential), [.signInAgain, .signInAgain, .fromURL], "settled once, on disk")

        let atB = try XCTUnwrap(store.session(for: moved))
        await eventually("signed out at B") { atB.status == .signedOut }
        XCTAssertEqual(atB.signInNeeded, "The update signed you out of this account.")
        XCTAssertEqual(store.session(for: never)?.signInNeeded, nil, "a record with nothing to send says nothing")
        XCTAssertEqual(store.records[0].account?.userID, "ada", "who it was stays, for signing back in")
        let toB = await sent(to: "b.example.org")
        XCTAssertEqual(toB, [], "nothing is presented at B")
    }

    func testATokenTheKeychainWontDeleteIsStillNeverPresented() async throws {
        tokens.refusesDeletes = true
        let store = try makeStore()
        XCTAssertEqual(try tokens.token(for: moved), "tok-from-a")
        let atB = try XCTUnwrap(store.session(for: moved))
        await eventually("signed out at B") { atB.status == .signedOut }
        try await Task.sleep(for: .milliseconds(100))
        let toB = await sent(to: "b.example.org")
        XCTAssertFalse(toB.contains { $0.contains("tok-from-a") }, "\(toB)")
        XCTAssertFalse(atB.queuesWhileAway, "no saved sign-in to queue for")
    }

    func testWhatTheOldAddressKeptIsNeverSentWhenTheSameUserSignsBackIn() async throws {
        try await oldAddressKeepsNothingThatIsSent()
    }

    func testARecordBuild278LeftWithoutATokenStillSendsNothingTheOldAddressKept() async throws {
        try tokens.setToken(nil, for: moved)
        try await oldAddressKeepsNothingThatIsSent()
    }

    private func oldAddressKeepsNothingThatIsSent() async throws {
        let arrangement = ArrangementKey(server: moved, account: "ada")
        RoomArrangement(directory: directory).setOrder(["secret-room", "lobby"], arrangement)
        try Data(#"{"\#(moved.uuidString)":{"secret-room":{"text":"half typed"}}}"#.utf8).write(to: directory.appending(path: "drafts.json"))
        FileReadPositionStore(directory: directory).advance("secret-room", to: LogID("900")!, server: moved, user: "ada")
        let ms = String(Int64(Date().timeIntervalSince1970 * 1000))
        let lines: [JSONValue] = [
            ["apron_archive": 1, "you": ["user_id": "ada"], "ladle_kept": ["rooms": ["secret-room": [
                "checkpoint": .string(ms), "older": false, "start": .string(ms), "caught_up_at": .number(ms),
            ]]]],
            ["joined": [["room_id": "secret-room"]]],
            ["messages": [["message_id": .string(ms), "log_id": .string(ms), "room_id": "secret-room", "from": ["user_id": "bob"],
                           "body": ["text": "kept at A"]]]],
        ]
        try FileHistoryFiles(directory: directory).write(Data(lines.map { $0.serialized() }.joined(separator: "\n").utf8),
                                                        for: KeptAccount(server: moved, userID: "ada"))
        let store = try makeStore()
        XCTAssertEqual(FileReadPositionStore(directory: directory).positions(server: moved, user: "ada"), [:], "A's read positions go at the update")
        XCTAssertNil(FileHistoryFiles(directory: directory).read(KeptAccount(server: moved, userID: "ada")), "and A's kept history")
        XCTAssertEqual(store.drafts[DraftKey(server: moved, roomID: "secret-room")].field.text, "half typed", "a draft stays: nothing sends it unasked")
        XCTAssertEqual(RoomArrangement(directory: directory).order(arrangement), ["secret-room", "lobby"], "and so does room order")

        let atB = try XCTUnwrap(store.session(for: moved))
        await eventually("signed out at B") { atB.status == .signedOut }
        let signIn = Task { try await atB.signIn(.token("tok-b")) }
        let socket = try XCTUnwrap(made.list.withLock { $0.last { $0.url.host() == "b.example.org" }?.transport })
        await eventually("auth sent") { await socket.sentLog.count >= 2 }
        let frames = await socket.sentLog.map { try! JSONValue(parsing: $0) }
        await socket.deliver(["id": frames[0]["id"]!, "result": ["you": ["user_id": "ada", "name": "Ada"], "token": "tok-b"]])
        await socket.deliver(["id": frames[1]["id"]!, "result": ["joined": []]])
        _ = try await signIn.value
        try await Task.sleep(for: .milliseconds(200))
        let toB = await sent(to: "b.example.org")
        XCTAssertFalse(toB.contains { $0.contains("secret-room") }, "\(toB)")
    }

    func testWhatTheOldAddressKeptThatCantBeDeletedLeavesTheRecordUnsettledAndSendsNothing() async throws {
        FileReadPositionStore(directory: directory).advance("secret-room", to: LogID("900")!, server: moved, user: "ada")
        let path = directory.path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: path)
        let store = try makeStore()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
        XCTAssertEqual(store.records.first { $0.id == moved }?.credential, .unproven, "unsettled while A's read positions are still there")
        let atB = try XCTUnwrap(store.session(for: moved))
        await eventually("signed out at B") { atB.status == .signedOut }
        XCTAssertEqual(atB.signInNeeded, ServerSession.updateUnfinished)

        do {
            _ = try await atB.signIn(.token("tok-b"))
            XCTFail("an unsettled record takes no sign-in")
        } catch {
            XCTAssertEqual(errorText(error), ServerSession.updateUnfinished)
        }
        try await Task.sleep(for: .milliseconds(200))
        let toB = await sent(to: "b.example.org")
        XCTAssertEqual(toB, [], "refused before anything goes, a credential included")
        for record in store.records { await store.session(for: record.id)?.stop() }

        let next = try makeStore()
        XCTAssertEqual(FileReadPositionStore(directory: directory).positions(server: moved, user: "ada"), [:], "the next launch tries again")
        XCTAssertNotEqual(next.records.first { $0.id == moved }?.credential, .unproven)
    }

    func testReadPositionsTheDeviceWontReadLeaveTheRecordUnsettled() async throws {
        FileReadPositionStore(directory: directory).advance("secret-room", to: LogID("900")!, server: moved, user: "ada")
        let file = directory.appending(path: "read-positions.json").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file)
        let store = try makeStore()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        XCTAssertEqual(store.records.first { $0.id == moved }?.credential, .unproven, "a file not read is not an empty one")
        for record in store.records { await store.session(for: record.id)?.stop() }
        let next = try makeStore()
        XCTAssertEqual(FileReadPositionStore(directory: directory).positions(server: moved, user: "ada"), [:])
        XCTAssertNotEqual(next.records.first { $0.id == moved }?.credential, .unproven)
    }

    func testAnUnsettledRecordTakesNoPasskeySignIn() async throws {
        FileReadPositionStore(directory: directory).advance("secret-room", to: LogID("900")!, server: moved, user: "ada")
        let file = directory.appending(path: "read-positions.json").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file)
        let store = try makeStore()
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
        let atB = try XCTUnwrap(store.session(for: moved))
        await eventually("signed out at B") { atB.status == .signedOut }
        do {
            _ = try await atB.usePasskey(.login, with: FailingAuthenticator(.invalidOptions))
            XCTFail("an unsettled record takes no passkey sign-in")
        } catch {
            XCTAssertEqual(errorText(error), ServerSession.updateUnfinished)
        }
        let toB = await sent(to: "b.example.org")
        XCTAssertEqual(toB, [])
    }

    func testKeptHistoryInAFolderTheDeviceWontReadLeavesTheRecordUnsettled() async throws {
        let account = KeptAccount(server: moved, userID: "ada")
        try FileHistoryFiles(directory: directory).write(Data("{}".utf8), for: account)
        // The parent, so `fileExists` can't see the record's folder at all.
        let folder = directory.appending(path: "History").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder)
        let store = try makeStore()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        XCTAssertEqual(store.records.first { $0.id == moved }?.credential, .unproven)
        XCTAssertNotNil(FileHistoryFiles(directory: directory).read(account), "still there, so still unsettled")
        for record in store.records { await store.session(for: record.id)?.stop() }
        let next = try makeStore()
        XCTAssertNil(FileHistoryFiles(directory: directory).read(account))
        XCTAssertNotEqual(next.records.first { $0.id == moved }?.credential, .unproven)
    }

    func testAKeychainThatWontSayIsTakenToHoldAToken() async throws {
        tokens.refusesReads = true
        let store = try makeStore()
        XCTAssertEqual(store.records.map(\.credential), [.signInAgain, .signInAgain, .signInAgain])
    }

    func testSigningInAgainSettlesTheRecordForGood() async throws {
        let store = try makeStore()
        let atB = try XCTUnwrap(store.session(for: moved))
        await eventually("signed out at B") { atB.status == .signedOut }
        let signIn = Task { try await atB.signIn(.token("tok-b")) }
        let socket = try XCTUnwrap(made.list.withLock { $0.last { $0.url.host() == "b.example.org" }?.transport })
        await eventually("auth sent") { await socket.sentLog.count >= 2 }
        let frames = await socket.sentLog.map { try! JSONValue(parsing: $0) }
        await socket.deliver(["id": frames[0]["id"]!, "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        await socket.deliver(["id": frames[1]["id"]!, "result": ["joined": []]])
        _ = try await signIn.value
        XCTAssertNil(atB.signInNeeded)
        XCTAssertEqual(try ServerStore(directory: directory).load().first?.credential, .fromURL, "the same account signing back in is saved as settled")
        for record in store.records { await store.session(for: record.id)?.stop() }

        let relaunched = try makeStore()
        XCTAssertEqual(try tokens.token(for: moved), "tok-b", "a settled record's token is kept at load")
        let again = try XCTUnwrap(relaunched.session(for: moved))
        let next = try XCTUnwrap(made.list.withLock { $0.last { $0.url.host() == "b.example.org" }?.transport })
        await eventually("resumed") { await next.sentLog.contains { $0.contains("tok-b") } }
        XCTAssertNil(again.signInNeeded)
    }
}
