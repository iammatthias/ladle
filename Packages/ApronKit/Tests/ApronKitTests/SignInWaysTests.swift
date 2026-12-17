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

    private func makeSession(_ record: ServerRecord) -> ServerSession {
        let counter = Mutex(0)
        let made = made
        let environment = ServerSession.Environment(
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
            passkeyDomains: PasskeyDomains("chat.example")
        )
        return ServerSession(record: record, tokens: tokens, proposals: proposals, environment: environment)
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

    func testANewAddressNeverGetsTheOldAddresssToken() async throws {
        var saved = record
        saved.account = ServerRecord.Account(userID: "ada", name: "Ada", scheme: "token")
        try tokens.setToken("st_1", for: saved.id)
        session = makeSession(saved)
        session.start()
        let first = await transport(0)
        _ = await frames(first, count: 2)
        await first.deliver(["id": "c1", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        await first.deliver(["id": "c2", "result": ["joined": []]])
        await eventually("signed in") { session.status == .signedIn }

        var moved = session.record
        moved.url = URL(string: "wss://other.example/ws")!
        await session.update(moved)
        let second = await transport(1)
        await eventually("signed out at the new address") { session.status == .signedOut }
        let sent = await second.sentLog
        XCTAssertEqual(sent, [], "no token goes to the new address (§3.2.1)")
        XCTAssertNil(try tokens.token(for: saved.id))
        XCTAssertNil(session.record.account)
        XCTAssertNil(session.you)
        XCTAssertEqual(session.record.url, URL(string: "wss://other.example/ws"))

        var renamed = session.record
        renamed.label = "Other"
        try tokens.setToken("st_2", for: saved.id)
        await session.update(renamed)
        XCTAssertEqual(try tokens.token(for: saved.id), "st_2", "a new name keeps the token")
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
        await socket.deliver(["id": "c4", "result": ["you": ["user_id": "ada", "name": "Ada"]]])
        try await finish.value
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
        await socket.deliver(["id": "c4", "result": [:]])
        try await approve.value
        XCTAssertEqual(session.record.account?.methods, ["token", "email"])
        XCTAssertNil(session.wayBack)
        XCTAssertEqual(session.status, .signedIn)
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
