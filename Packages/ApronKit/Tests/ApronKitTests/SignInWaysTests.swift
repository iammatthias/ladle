import Foundation
import Synchronization
import XCTest
@testable import ApronKit

/// A passkey sheet that hands back a fixed credential, and records what it was asked.
@MainActor
final class StubAuthenticator: PasskeyAuthenticator {
    var asked: [(PasskeyChallenge, String)] = []
    let credential: PasskeyCredential

    init(_ credential: PasskeyCredential) { self.credential = credential }

    func credential(for challenge: PasskeyChallenge, name: String) async throws -> PasskeyCredential {
        asked.append((challenge, name))
        return credential
    }
}

/// A passkey sheet that fails, as a dismissed sheet or a platform error does.
@MainActor
final class FailingAuthenticator: PasskeyAuthenticator {
    var asked = 0
    let error: PasskeyError

    init(_ error: PasskeyError) { self.error = error }

    func credential(for challenge: PasskeyChallenge, name: String) async throws -> PasskeyCredential {
        asked += 1
        throw error
    }
}

@MainActor
final class SignInWaysTests: XCTestCase {
    static let greeting: JSONValue = ["method": "server", "params": [
        "apron": 11, "auth": ["webauthn", "email", "external", "token", "guest"], "capabilities": ["history", "rooms"],
    ]]
    let record = ServerRecord(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, url: URL(string: "wss://chat.example/ws")!)
    let tokens = InMemoryTokenStore()
    let made = Transports()
    let proposals = Proposals()
    let assertion = PasskeyCredential.assertion(id: Data([1]), clientDataJSON: Data("{}".utf8), authenticatorData: Data([2]),
                                                signature: Data([3]), userHandle: Data([4]), attachment: .platform)
    var session: ServerSession!

    override func setUp() async throws {
        session = makeSession(record)
    }

    override func tearDown() async throws {
        await session.stop()
    }

    private func makeSession(_ record: ServerRecord, domains: PasskeyDomains = PasskeyDomains("chat.example")) -> ServerSession {
        ServerSession(record: record, tokens: tokens, proposals: proposals, environment: makeEnvironment(domains: domains))
    }

    private func makeEnvironment(domains: PasskeyDomains) -> ServerSession.Environment {
        let counter = Mutex(0)
        let made = made
        return ServerSession.Environment(
            makeTransport: { _ in
                let transport = FakeTransport()
                made.made.withLock { $0.append(transport) }
                Task { await transport.deliver(SignInWaysTests.greeting) }
                return transport
            },
            sleep: { _ in try await Task.sleep(for: .milliseconds(10)) },
            jitter: { 1 },
            makeRequestID: { counter.withLock { $0 += 1; return "c\($0)" } },
            makeState: { "q8Rz" },
            agent: "ladle-ios/test",
            now: { Date(timeIntervalSince1970: 1_800_000_000) },
            passkeyDomains: domains
        )
    }

    private func transport(_ index: Int) async -> FakeTransport {
        await eventually("transport \(index)") { made.made.withLock { $0.count > index } }
        return made.made.withLock { $0[index] }
    }

    private func frames(_ transport: FakeTransport, count: Int) async -> [String] {
        await eventually("\(count) frames") { await transport.sentLog.count >= count }
        return await Array(transport.sentLog.prefix(count))
    }

    func testAPasskeySignsInWithBothStepsOnOneConnection() async throws {
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let sheet = StubAuthenticator(assertion)
        let signIn = Task { try await session.usePasskey(.login, with: sheet) }
        let begin = await frames(socket, count: 1)
        XCTAssertEqual(begin[0], #"{"id":"c1","method":"auth","params":{"action":"login","agent":"ladle-ios/test","scheme":"webauthn","step":"begin"}}"#)
        await socket.deliver(["id": "c1", "result": ["challenge_id": "ch1", "public_key": ["challenge": "AAEC", "rpId": "chat.example", "userVerification": "required"]]])
        let finish = await frames(socket, count: 3)
        XCTAssertEqual(finish[1], #"{"id":"c2","method":"auth","params":{"action":"login","agent":"ladle-ios/test","challenge_id":"ch1","credential":{"authenticatorAttachment":"platform","clientExtensionResults":{},"id":"AQ","rawId":"AQ","response":{"authenticatorData":"Ag","clientDataJSON":"e30","signature":"Aw","userHandle":"BA"},"type":"public-key"},"scheme":"webauthn","step":"finish"}}"#)
        XCTAssertEqual(finish[2], #"{"id":"c3","method":"room_list","params":{"filter":"joined","members":true}}"#)
        await socket.deliver(["id": "c2", "result": ["you": ["user_id": "ada", "name": "Ada"], "token": "st_1"]])
        await socket.deliver(["id": "c3", "result": ["joined": []]])
        let you = try await signIn.value
        XCTAssertEqual(you.userID, "ada")
        XCTAssertEqual(sheet.asked.map(\.0.rpID), ["chat.example"])
        XCTAssertEqual(session.record.account, ServerRecord.Account(userID: "ada", name: "Ada", scheme: "webauthn"))
        XCTAssertEqual(try tokens.token(for: record.id), "st_1")
        XCTAssertNil(session.wayBack, "a passkey account has a way back")
    }

    func testAForeignRelyingPartyNeverReachesTheSheet() async throws {
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let sheet = StubAuthenticator(assertion)
        let signIn = Task { try await session.usePasskey(.login, with: sheet) }
        _ = await frames(socket, count: 1)
        await socket.deliver(["id": "c1", "result": ["challenge_id": "ch1", "public_key": ["challenge": "AAEC", "rpId": "apron.chat"]]])
        do {
            _ = try await signIn.value
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(errorText(error), "This server (chat.example) asked for a passkey for apron.chat, which is not its own.")
        }
        XCTAssertTrue(sheet.asked.isEmpty)
    }

    func testTheDomainAWildcardNamesNeverReachesTheSheet() async throws {
        await session.stop()
        session = makeSession(ServerRecord(id: record.id, url: URL(string: "wss://chat.example.org/ws")!, origin: "https://example.org"),
                              domains: PasskeyDomains("*.example.org"))
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let sheet = StubAuthenticator(assertion)
        let signIn = Task { try await session.usePasskey(.login, with: sheet) }
        _ = await frames(socket, count: 1)
        await socket.deliver(["id": "c1", "result": ["challenge_id": "ch1", "public_key": ["challenge": "AAEC", "rpId": "example.org"]]])
        do {
            _ = try await signIn.value
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(errorText(error), PasskeyDomains.unavailableWords(for: "example.org"))
        }
        XCTAssertTrue(sheet.asked.isEmpty)
    }

    func testARefusedTokenHoldsAPasskeyAccountForATap() async throws {
        var saved = record
        saved.account = ServerRecord.Account(userID: "ada", name: "Ada", scheme: "webauthn")
        try tokens.setToken("st_old", for: saved.id)
        session = makeSession(saved)
        session.start()
        let socket = await transport(0)
        _ = await frames(socket, count: 2)
        await socket.deliver(["id": "c1", "error": ["code": -32001, "message": "Session expired"]])
        await eventually("held") { session.passkeyHold }
        XCTAssertEqual(session.signInNeeded, "Session expired")
        XCTAssertEqual(session.heldAccount?.userID, "ada")
    }

    func testATokenThatExpiresWhileSignedInHoldsAPasskeyAccountOnReconnect() async throws {
        var saved = record
        saved.account = ServerRecord.Account(userID: "ada", name: "Ada", scheme: "webauthn")
        try tokens.setToken("st_1", for: saved.id)
        session = makeSession(saved)
        session.start()
        let first = await transport(0)
        _ = await frames(first, count: 2)
        await first.deliver(["id": "c1", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        await first.deliver(["id": "c2", "result": ["joined": []]])
        await eventually("signed in") { session.status == .signedIn }
        XCTAssertFalse(session.passkeyHold)

        await first.close(code: 1000, reason: "")
        let second = await transport(1)
        XCTAssertEqual(session.record.account?.scheme, "webauthn", "resuming keeps how the account signed in")
        _ = await frames(second, count: 2)
        await second.deliver(["id": "c3", "error": ["code": -32001, "message": "Session expired"]])
        await eventually("held after the resume is refused") { session.passkeyHold }
        XCTAssertEqual(session.signInNeeded, "Session expired")
    }

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let passkeyPage: JSONValue = ["url": "https://chat.example/passkey?action=login"]
    private static let loginOptions: JSONValue = ["challenge_id": "ch1", "public_key": ["challenge": "AAEC", "rpId": "chat.example"], "external": passkeyPage]

    private func query(_ authorization: Authorization) -> [String: String] {
        let items = URLComponents(url: authorization.request.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }

    private func passkeyRoute(_ action: PasskeyAction, sheet: any PasskeyAuthenticator, begin: JSONValue, on socket: FakeTransport, at index: Int = 0) async throws -> PasskeyPageRoute? {
        let use = Task { try await session.usePasskey(action, with: sheet) }
        _ = await frames(socket, count: index + 1)
        await socket.deliver(["id": .string("c\(index + 1)"), "result": begin])
        do {
            _ = try await use.value
            return nil
        } catch let route as PasskeyPageRoute {
            return route
        }
    }

    func testAPasskeyThisBuildCantUseGoesToTheServersPageAndFinishesWithItsCode() async throws {
        session = makeSession(record, domains: .none)
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let sheet = StubAuthenticator(assertion)
        guard case .needed(let authorization) = try await passkeyRoute(.login, sheet: sheet, begin: Self.loginOptions, on: socket) else {
            return XCTFail("expected the page")
        }
        XCTAssertTrue(sheet.asked.isEmpty, "the sheet can't serve chat.example here")
        XCTAssertEqual(authorization.purpose, .passkey(.login, account: nil, since: nil))
        XCTAssertEqual(query(authorization)["action"], "login")
        XCTAssertNil(query(authorization)["login_hint"], "no account was signed in here")
        XCTAssertNil(query(authorization)["rp_id_last"], "the device was never asked")

        let finish = Task { try await session.finish(authorization, returnedTo: URL(string: "app.ladle.ios:/signed-in?code=Pk9&state=q8Rz&iss=https://chat.example")!) }
        let sent = await frames(socket, count: 3)
        XCTAssertEqual(sent[1], #"{"id":"c2","method":"auth","params":{"action":"login","agent":"ladle-ios/test","client_id":"app.ladle.ios","code":"Pk9","code_verifier":"q8Rz","redirect_uri":"app.ladle.ios:/signed-in","scheme":"webauthn","step":"finish"}}"#)
        XCTAssertEqual(sent[2], #"{"id":"c3","method":"room_list","params":{"filter":"joined","members":true}}"#)
        await socket.deliver(["id": "c2", "result": ["you": ["user_id": "ada", "name": "Ada"], "token": "st_1"]])
        await socket.deliver(["id": "c3", "result": ["joined": []]])
        try await finish.value
        XCTAssertEqual(session.record.account?.scheme, "webauthn")
        XCTAssertEqual(try tokens.token(for: record.id), "st_1")
        XCTAssertEqual(session.record.passkeyPageSince, Self.now, "the page worked: the next sign-in goes there")
    }

    func testABeginWithOnlyThePageGoesThere() async throws {
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let route = try await passkeyRoute(.login, sheet: StubAuthenticator(assertion), begin: ["external": Self.passkeyPage], on: socket)
        XCTAssertEqual(route?.authorization.purpose, .passkey(.login, account: nil, since: nil))
        if case .needed = route {} else { XCTFail("expected the page to open") }
    }

    func testADismissedSheetOffersThePageNamingTheAccountAndTheRPIDTried() async throws {
        var saved = record
        saved.account = ServerRecord.Account(userID: "ada", name: "Ada", scheme: "webauthn")
        session = makeSession(saved)
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let sheet = FailingAuthenticator(.cancelled)
        guard case .offered(let authorization, nil) = try await passkeyRoute(.login, sheet: sheet, begin: Self.loginOptions, on: socket) else {
            return XCTFail("expected an offer")
        }
        XCTAssertEqual(sheet.asked, 1)
        XCTAssertEqual(query(authorization)["login_hint"], "ada")
        XCTAssertEqual(query(authorization)["rp_id_last"], "chat.example")
        XCTAssertEqual(PasskeyPageRoute.offered(authorization, refusal: nil).offerWords, "Didn’t find your passkey?")
        let sent = await socket.sentLog.count
        XCTAssertEqual(sent, 1, "an offer opens nothing and finishes nothing")

        let failed = try await passkeyRoute(.login, sheet: FailingAuthenticator(.failed("Bitwarden failed")), begin: Self.loginOptions, on: socket, at: 1)
        guard case .offered(let other, nil) = failed else { return XCTFail("expected an offer") }
        XCTAssertNil(query(other)["rp_id_last"], "a platform failure never asked the device")
    }

    func testARefusedPasskeyOffersThePageWithTheServersWords() async throws {
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let use = Task { try await session.usePasskey(.login, with: StubAuthenticator(assertion)) }
        _ = await frames(socket, count: 1)
        await socket.deliver(["id": "c1", "result": Self.loginOptions])
        _ = await frames(socket, count: 3)
        await socket.deliver(["id": "c2", "error": ["code": -32001, "message": "Unknown passkey"]])
        do {
            _ = try await use.value
            XCTFail("expected an offer")
        } catch let route as PasskeyPageRoute {
            guard case .offered(let authorization, "Unknown passkey") = route else { return XCTFail("\(route)") }
            XCTAssertEqual(route.offerWords, "Unknown passkey.")
            XCTAssertEqual(query(authorization)["rp_id_last"], "chat.example")
        }
    }

    func testWithoutAPageAPasskeyFailsAsBefore() async throws {
        session = makeSession(record, domains: .none)
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let use = Task { try await session.usePasskey(.login, with: StubAuthenticator(assertion)) }
        _ = await frames(socket, count: 1)
        await socket.deliver(["id": "c1", "result": ["challenge_id": "ch1", "public_key": ["challenge": "AAEC", "rpId": "chat.example"]]])
        do {
            _ = try await use.value
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(errorText(error), PasskeyDomains.unavailableWords(for: "chat.example"))
        }
        let empty = Task { try await session.usePasskey(.login, with: StubAuthenticator(assertion)) }
        _ = await frames(socket, count: 2)
        await socket.deliver(["id": "c2", "result": [:]])
        do {
            _ = try await empty.value
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(errorText(error), "This server’s passkeys work only in its own apps and website.")
        }
    }

    func testThePageWhereASignInWorkedIsGoneToFirstFor30DaysFromTheFirstTime() async throws {
        var saved = record
        let since = Self.now.addingTimeInterval(-29 * 24 * 60 * 60)
        saved.passkeyPageSince = since
        session = makeSession(saved)
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let sheet = StubAuthenticator(assertion)
        guard case .needed(let authorization) = try await passkeyRoute(.login, sheet: sheet, begin: Self.loginOptions, on: socket) else {
            return XCTFail("expected the page")
        }
        XCTAssertTrue(sheet.asked.isEmpty, "the device isn't asked first")
        XCTAssertNil(session.record.passkeyPageSince, "taken, it is used up until the page works again")
        let finish = Task { try await session.finish(authorization, returnedTo: URL(string: "app.ladle.ios:/signed-in?code=Pk9&state=q8Rz")!) }
        _ = await frames(socket, count: 3)
        await socket.deliver(["id": "c2", "result": ["you": ["user_id": "ada"], "token": "st_1"]])
        await socket.deliver(["id": "c3", "result": ["joined": []]])
        try await finish.value
        XCTAssertEqual(session.record.passkeyPageSince, since, "kept from the first time, not renewed")

        var stale = record
        stale.passkeyPageSince = Self.now.addingTimeInterval(-30 * 24 * 60 * 60)
        await session.stop()
        try tokens.setToken(nil, for: record.id)
        session = makeSession(stale)
        session.start()
        let next = await transport(1)
        await eventually("signed out") { session.status == .signedOut }
        let asked = StubAuthenticator(assertion)
        let use = Task { try await session.usePasskey(.login, with: asked) }
        _ = await frames(next, count: 1)
        await next.deliver(["id": "c1", "result": Self.loginOptions])
        _ = await frames(next, count: 3)
        XCTAssertEqual(asked.asked.count, 1, "after 30 days the device is asked first again")
        await next.deliver(["id": "c2", "result": ["you": ["user_id": "ada"], "token": "st_2"]])
        await next.deliver(["id": "c3", "result": ["joined": []]])
        _ = try await use.value
        XCTAssertNil(session.record.passkeyPageSince)
    }

    func testThePagesMemoryOutlivesTheSignInSheetSavingItsOlderCopyOfTheRecord() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "apron-page-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(serverStore: ServerStore(directory: directory), tokens: tokens, environment: makeEnvironment(domains: .none))
        let opened = store.add(record).record
        let live = try XCTUnwrap(store.session(for: record.id))
        let socket = await transport(0)
        await eventually("signed out") { live.status == .signedOut }
        let use = Task { try await live.usePasskey(.login, with: StubAuthenticator(assertion)) }
        _ = await frames(socket, count: 1)
        await socket.deliver(["id": "c1", "result": Self.loginOptions])
        let authorization: Authorization
        do {
            _ = try await use.value
            return XCTFail("expected the page")
        } catch PasskeyPageRoute.needed(let needed) {
            authorization = needed
        }
        let finish = Task { try await live.finish(authorization, returnedTo: URL(string: "app.ladle.ios:/signed-in?code=Pk9&state=q8Rz")!) }
        _ = await frames(socket, count: 3)
        await socket.deliver(["id": "c2", "result": ["you": ["user_id": "ada", "name": "Ada"], "token": "st_1"]])
        await socket.deliver(["id": "c3", "result": ["joined": []]])
        try await finish.value

        // The sheet opened before the sign-in, then saves a new name with the record it opened on.
        var renamed = opened
        renamed.label = "Work"
        try await store.save(renamed)
        XCTAssertEqual(live.record.passkeyPageSince, Self.now)
        XCTAssertEqual(live.record.account?.userID, "ada")
        let saved = try XCTUnwrap(ServerStore(directory: directory).load().first)
        XCTAssertEqual(saved.label, "Work")
        XCTAssertEqual(saved.passkeyPageSince, Self.now)
        XCTAssertEqual(saved.account?.userID, "ada")
    }

    func testAPassKeyAddedOnThePageFinishesOnTheConnectionSignedInToItsAccount() async throws {
        session = makeSession(record, domains: .none)
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let signIn = Task { try await session.signIn(.token("apron_invite_x")) }
        _ = await frames(socket, count: 2)
        await socket.deliver(["id": "c1", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        await socket.deliver(["id": "c2", "result": ["joined": []]])
        _ = try await signIn.value

        let register: JSONValue = ["challenge_id": "ch2", "public_key": ["challenge": "AAEC", "rp": ["id": "chat.example"], "user": ["id": "aA", "name": "ada"]],
                                   "external": ["url": "https://chat.example/passkey?action=register"]]
        guard case .needed(let authorization) = try await passkeyRoute(.register, sheet: StubAuthenticator(assertion), begin: register, on: socket, at: 2) else {
            return XCTFail("expected the page")
        }
        XCTAssertEqual(authorization.purpose, .passkey(.register, account: "ada", since: nil))
        XCTAssertNil(query(authorization)["login_hint"], "a hint for a login only")
        XCTAssertEqual(PasskeyPageRoute.offered(authorization, refusal: nil).offerWords, "Couldn’t save a passkey here?")
        let finish = Task { try await session.finish(authorization, returnedTo: URL(string: "app.ladle.ios:/signed-in?code=Rg2&state=q8Rz")!) }
        let sent = await frames(socket, count: 4)
        XCTAssertEqual(sent[3], #"{"id":"c4","method":"auth","params":{"action":"register","agent":"ladle-ios/test","client_id":"app.ladle.ios","code":"Rg2","code_verifier":"q8Rz","redirect_uri":"app.ladle.ios:/signed-in","scheme":"webauthn","step":"finish"}}"#)
        await socket.deliver(["id": "c4", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        try await finish.value
        XCTAssertEqual(session.record.account?.methods, ["token", "webauthn"])
        XCTAssertEqual(try tokens.token(for: record.id), "apron_invite_x", "a finish without a token keeps the saved one")
        XCTAssertTrue(session.resumable)
        XCTAssertNil(session.record.passkeyPageSince, "only a login is remembered")
        let count = await socket.sentLog.count
        XCTAssertEqual(count, 4, "no room listing: adding a passkey signs no one in")
    }

    private static let page = "https://chat.example/oauth/authorize?scope=a+b"
    private static let opened = "https://chat.example/oauth/authorize?scope=a+b&response_type=code&client_id=app.ladle.ios"
        + "&redirect_uri=app.ladle.ios%3A%2Fsigned-in&code_challenge=HrSLEQcHf1aloFOYF6lJZ0eoX2EWP_AEhbUUq-fsapc"
        + "&code_challenge_method=S256&state=q8Rz&resource=https%3A%2F%2Fchat.example"

    private func begin(prefer: String? = nil, result: JSONValue) async throws -> (FakeTransport, Authorization) {
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let begin = Task { try await session.signIn(.externalBegin(prefer: prefer)) }
        _ = await frames(socket, count: 1)
        await socket.deliver(["id": "c1", "result": result])
        guard case .authorize(let authorization) = try await begin.value else { throw PasskeyError.invalidOptions }
        return (socket, authorization)
    }

    func testExternalSignInOpensThePageWithPKCEAndRedeemsTheCode() async throws {
        let (socket, authorization) = try await begin(prefer: "github", result: ["external": ["url": .string(Self.page)]])
        let sent = await frames(socket, count: 1)
        XCTAssertEqual(sent[0], #"{"id":"c1","method":"auth","params":{"agent":"ladle-ios/test","ext":{"auth_external":{"prefer":"github"}},"scheme":"external"}}"#)
        XCTAssertEqual(authorization.purpose, .signIn)
        XCTAssertEqual(authorization.request.url.absoluteString, Self.opened, "the server's query kept as sent, PKCE S256, resource from the address")
        XCTAssertEqual(session.status, .signedOut, "a begin signs no one in")

        let finish = Task { try await session.finish(authorization, returnedTo: URL(string: "app.ladle.ios:/signed-in?code=Hk41x9&state=q8Rz&iss=https://chat.example")!) }
        let redeemed = await frames(socket, count: 3)
        XCTAssertEqual(redeemed[1], #"{"id":"c2","method":"auth","params":{"agent":"ladle-ios/test","client_id":"app.ladle.ios","code":"Hk41x9","code_verifier":"q8Rz","redirect_uri":"app.ladle.ios:/signed-in","scheme":"external"}}"#)
        XCTAssertEqual(redeemed[2], #"{"id":"c3","method":"room_list","params":{"filter":"joined","members":true}}"#)
        await socket.deliver(["id": "c2", "result": ["you": ["user_id": "ada", "name": "Ada"], "token": "st_1"]])
        await socket.deliver(["id": "c3", "result": ["joined": []]])
        try await finish.value
        XCTAssertEqual(session.record.account?.scheme, "external")
        XCTAssertEqual(try tokens.token(for: record.id), "st_1")
    }

    func testACodeRedeemsOnANewConnectionWhenTheBeginsClosed() async throws {
        let (socket, authorization) = try await begin(result: ["external": ["url": .string(Self.page)]])
        await socket.close(code: 1000, reason: "")
        let second = await transport(1)
        await eventually("signed out on the next connection") { session.status == .signedOut }
        let finish = Task { try await session.finish(authorization, returnedTo: URL(string: "app.ladle.ios:/signed-in?code=Hk41x9&state=q8Rz")!) }
        let sent = await frames(second, count: 2)
        XCTAssertTrue(sent[0].contains(#""code":"Hk41x9""#), "an answer without iss is taken: state ties it to this request")
        await second.deliver(["id": "c2", "result": ["you": ["user_id": "ada"], "token": "st_1"]])
        await second.deliver(["id": "c3", "result": ["joined": []]])
        try await finish.value
        XCTAssertEqual(session.status, .signedIn)
    }

    func testAnAnswerForAnotherRequestOrFromAnotherIssuerIsNotRedeemed() async throws {
        let (socket, authorization) = try await begin(result: ["external": ["url": .string(Self.page), "issuer": "https://login.example"]])
        XCTAssertEqual(authorization.request.issuer, "https://login.example")
        let answers = [
            ("app.ladle.ios:/signed-in?code=Hk41x9&state=other&iss=https://login.example", "That sign-in came back for another request, so Ladle didn’t use it. Try again."),
            ("app.ladle.ios:/signed-in?code=Hk41x9&iss=https://login.example", "That sign-in came back for another request, so Ladle didn’t use it. Try again."),
            ("app.ladle.ios:/signed-in?code=Hk41x9&state=q8Rz&iss=https://chat.example", "That sign-in came back from https://chat.example, not this server’s sign-in page, so Ladle didn’t use it. Try again."),
            ("app.ladle.ios:/signed-in?error=access_denied&state=q8Rz", "Cancelled."),
            ("app.ladle.ios:/signed-in?error=server_error&error_description=Upstream%20down&state=q8Rz", "The sign-in page couldn’t sign you in (Upstream down). Try again."),
            ("app.ladle.ios:/signed-in?state=q8Rz", "The sign-in page couldn’t sign you in. Try again."),
        ]
        for (answer, words) in answers {
            do {
                try await session.finish(authorization, returnedTo: URL(string: answer)!)
                XCTFail("redeemed \(answer)")
            } catch {
                XCTAssertEqual(errorText(error), words, answer)
            }
        }
        let sent = await socket.sentLog.count
        XCTAssertEqual(sent, 1, "nothing but the begin went out")
    }

    func testALoopbackServerAnywhereIn127Slash8SignsInOnItsOwnHTTPPage() async throws {
        await session.stop()
        session = makeSession(ServerRecord(id: record.id, url: URL(string: "ws://127.0.0.2:8080/ws")!))
        let (_, authorization) = try await begin(result: ["external": ["url": "http://127.0.0.2:8080/oauth/authorize"]])
        XCTAssertEqual(authorization.request.resource, "http://127.0.0.2:8080", "a ws:// loopback server's origin is http://")
        XCTAssertEqual(query(authorization)["resource"], "http://127.0.0.2:8080")
        XCTAssertEqual(authorization.request.url.host(), "127.0.0.2")
    }

    func testAnExternalPageThatIsNotHTTPSIsRefused() async throws {
        do {
            _ = try await begin(result: ["external": ["url": "javascript:alert(1)"]])
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(errorText(error), "The server’s sign-in page isn’t a secure web address, so Ladle won’t open it.")
        }
        XCTAssertEqual(session.status, .signedOut)
    }

    func testAnExternalIdentityIsAddedOnlyOnTheConnectionSignedInToItsAccount() async throws {
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let signIn = Task { try await session.signIn(.token("apron_invite_x")) }
        _ = await frames(socket, count: 2)
        await socket.deliver(["id": "c1", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        await socket.deliver(["id": "c2", "result": ["joined": []]])
        _ = try await signIn.value

        let begin = Task { try await session.beginExternalAddition(prefer: "bluesky") }
        let sent = await frames(socket, count: 3)
        XCTAssertEqual(sent[2], #"{"id":"c3","method":"auth","params":{"agent":"ladle-ios/test","ext":{"auth_external":{"prefer":"bluesky"}},"scheme":"external"}}"#)
        await socket.deliver(["id": "c3", "result": ["external": ["url": .string(Self.page)]]])
        let authorization = try await begin.value
        XCTAssertEqual(authorization.purpose, .addExternal(account: "ada"))

        let finish = Task { try await session.finish(authorization, returnedTo: URL(string: "app.ladle.ios:/signed-in?code=Hk41x9&state=q8Rz&iss=https://chat.example")!) }
        let redeemed = await frames(socket, count: 4)
        XCTAssertEqual(redeemed[3], #"{"id":"c4","method":"auth","params":{"client_id":"app.ladle.ios","code":"Hk41x9","code_verifier":"q8Rz","redirect_uri":"app.ladle.ios:/signed-in","scheme":"external"}}"#)
        await socket.deliver(["id": "c4", "result": ["you": ["user_id": "ada", "name": "Ada"], "token": "st_3"]])
        try await finish.value
        XCTAssertEqual(try tokens.token(for: record.id), "st_3", "the token the addition rotated to replaces the saved one")
        XCTAssertEqual(session.record.account?.methods, ["token", "external"])
        XCTAssertEqual(session.status, .signedIn)

        await session.signOut()
        do {
            try await session.finish(authorization, returnedTo: URL(string: "app.ladle.ios:/signed-in?code=Hk41x9&state=q8Rz")!)
            XCTFail("an addition's code never signs in")
        } catch {
            XCTAssertEqual(errorText(error), "This sign-in was being added to @ada, which isn’t signed in here now. Sign in as @ada, and add it again.")
        }
    }

    func testAnEmailIsAddedOnTheSignedInConnectionAndEndsTheNudge() async throws {
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let signIn = Task { try await session.signIn(.token("apron_invite_x")) }
        _ = await frames(socket, count: 2)
        await socket.deliver(["id": "c1", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        await socket.deliver(["id": "c2", "result": ["joined": []]])
        _ = try await signIn.value
        XCTAssertEqual(session.wayBack, [.webauthn, .email, .external])

        let propose = Task { try await session.proposeEmailAddition(" ada@example.com ") }
        let sent = await frames(socket, count: 3)
        XCTAssertEqual(sent[2], #"{"id":"c3","method":"auth","params":{"agent":"ladle-ios/test","email":"ada@example.com","scheme":"email","state":"q8Rz"}}"#)
        await socket.deliver(["id": "c3", "result": [:]])
        try await propose.value
        XCTAssertEqual(session.pendingAddition?.email, "ada@example.com")
        XCTAssertEqual(proposals.find("q8Rz", now: Date(timeIntervalSince1970: 1_800_000_000))?.account, "ada")

        let approve = Task { try await session.approveAddition(code: "418092") }
        let approval = await frames(socket, count: 4)
        XCTAssertEqual(approval[3], #"{"id":"c4","method":"auth","params":{"scheme":"email","token":"418092"}}"#)
        await socket.deliver(["id": "c4", "result": ["you": ["user_id": "ada", "name": "Ada"], "token": "st_4"]])
        try await approve.value
        XCTAssertEqual(try tokens.token(for: record.id), "st_4", "the token the addition rotated to replaces the saved one")
        XCTAssertEqual(session.record.account?.methods, ["token", "email"])
        XCTAssertNil(session.wayBack)
        XCTAssertEqual(session.status, .signedIn)
    }

    func testALinkPastedAsAnAdditionsCodeIsNotSentAsOne() async throws {
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let signIn = Task { try await session.signIn(.token("apron_invite_x")) }
        _ = await frames(socket, count: 2)
        await socket.deliver(["id": "c1", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        await socket.deliver(["id": "c2", "result": ["joined": []]])
        _ = try await signIn.value
        let propose = Task { try await session.proposeEmailAddition("ada@example.com") }
        _ = await frames(socket, count: 3)
        await socket.deliver(["id": "c3", "result": [:]])
        try await propose.value

        for pasted in ["https://link.apron.chat/#server=wss://other.example/ws&token=TOKB", "https://link.apron.chat/#server=wss://other.example/ws&%74oken=TOKB",
                       "apron:?server=wss://other.example/ws&token=TOKB"] {
            do {
                try await session.approveAddition(code: pasted)
                XCTFail("\(pasted) went as a code")
            } catch {
                XCTAssertEqual(errorText(error), "That’s a link, not a code. Open the link from the email, or type its code here.")
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        let all = await socket.sentLog
        XCTAssertFalse(all.contains { $0.contains("TOKB") }, "the link's token goes nowhere it doesn't name")
        XCTAssertNotNil(session.pendingAddition, "the addition is still open for its code")
    }

    func testAnEmailLinkAddedToAnAccountSavesARotatedTokenAndKeepsTheSavedOneOtherwise() async throws {
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let signIn = Task { try await session.signIn(.token("apron_invite_x")) }
        _ = await frames(socket, count: 2)
        await socket.deliver(["id": "c1", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        await socket.deliver(["id": "c2", "result": ["joined": []]])
        _ = try await signIn.value

        let first = Task { try await session.approveAddition(link: "Hk41x9", proposal: nil) }
        let sent = await frames(socket, count: 3)
        XCTAssertEqual(sent[2], #"{"id":"c3","method":"auth","params":{"scheme":"email","token":"Hk41x9"}}"#)
        await socket.deliver(["id": "c3", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        try await first.value
        XCTAssertEqual(try tokens.token(for: record.id), "apron_invite_x", "a result without a token keeps the saved one")

        let second = Task { try await session.approveAddition(link: "Jm52y0", proposal: nil) }
        _ = await frames(socket, count: 4)
        await socket.deliver(["id": "c4", "result": ["you": ["user_id": "ada", "name": "Ada"], "token": "st_5"]])
        try await second.value
        XCTAssertEqual(try tokens.token(for: record.id), "st_5", "the token the addition rotated to replaces the saved one")
    }

    func testAPasskeyAddedToAnAccountKeepsHowItSignedIn() async throws {
        session.start()
        let socket = await transport(0)
        await eventually("signed out") { session.status == .signedOut }
        let signIn = Task { try await session.signIn(.token("apron_invite_x")) }
        _ = await frames(socket, count: 2)
        await socket.deliver(["id": "c1", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        await socket.deliver(["id": "c2", "result": ["joined": []]])
        _ = try await signIn.value

        let sheet = StubAuthenticator(.registration(id: Data([9]), clientDataJSON: Data("{}".utf8), attestationObject: Data([0xA0]), attachment: nil))
        let add = Task { try await session.usePasskey(.register, with: sheet) }
        let begin = await frames(socket, count: 3)
        XCTAssertEqual(begin[2], #"{"id":"c3","method":"auth","params":{"action":"register","agent":"ladle-ios/test","scheme":"webauthn","step":"begin"}}"#)
        await socket.deliver(["id": "c3", "result": ["challenge_id": "ch2", "public_key": [
            "challenge": "AAEC", "rp": ["id": "chat.example"], "user": ["id": "aA", "name": "ada", "displayName": "Ada"],
        ]]])
        let finish = await frames(socket, count: 4)
        XCTAssertTrue(finish[3].contains(#""step":"finish""#))
        await socket.deliver(["id": "c4", "result": ["you": ["user_id": "ada", "name": "Ada"], "token": "st_2"]])
        _ = try await add.value
        XCTAssertEqual(sheet.asked.map(\.1), ["Ada"], "labelled with the account's name")
        XCTAssertEqual(session.record.account?.methods, ["token", "webauthn"])
        XCTAssertEqual(try tokens.token(for: record.id), "st_2")
        let sentCount = await socket.sentLog.count
        XCTAssertEqual(sentCount, 4, "no room listing: adding a passkey signs no one in")
    }
}
