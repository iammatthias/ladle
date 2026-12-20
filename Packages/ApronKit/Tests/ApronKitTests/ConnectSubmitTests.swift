import Foundation
import Synchronization
import XCTest
@testable import ApronKit

/// The Connect sheet's submit, as the sheet runs it: the form saved through the store, then
/// `SessionStore.signIn(_:on:)` on that record's session, against scripted servers at two
/// addresses. A sign-in link's token goes only to the server it names, and a link with the
/// `state` of this device's proposal only from the server proposed to (§3.2.1, §4.11.2).
@MainActor
final class ConnectSubmitTests: XCTestCase {
    private static let greeting: JSONValue = ["method": "server", "params": ["apron": 11, "auth": ["email", "token"], "capabilities": ["rooms"]]]
    private let urlA = URL(string: "wss://a.example/ws")!
    private let urlB = URL(string: "wss://b.example/ws")!
    /// In the past, so anything reading the real clock instead of this one finds every proposal expired.
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let tokens = InMemoryTokenStore()
    private final class Made: Sendable {
        let list = Mutex<[(host: String, transport: FakeTransport)]>([])
    }

    private let made = Made()
    private var store: SessionStore!

    override func setUp() async throws {
        let counter = Mutex(0)
        let made = made
        let now = now
        store = SessionStore(serverStore: nil, tokens: tokens, environment: ServerSession.Environment(
            makeTransport: { record in
                let transport = FakeTransport()
                made.list.withLock { $0.append((record.url.host() ?? "", transport)) }
                Task { await transport.deliver(ConnectSubmitTests.greeting) }
                return transport
            },
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },
            jitter: { 1 },
            makeRequestID: { counter.withLock { $0 += 1; return "r\($0)" } },
            makeState: { counter.withLock { $0 += 1; return "state\($0)" } },
            agent: "ladle-ios/test",
            now: { now }
        ))
    }

    override func tearDown() async throws {
        for record in store?.records ?? [] { await store.session(for: record.id)?.stop() }
    }

    private func transport(_ host: String) async -> FakeTransport {
        await eventually("a connection to \(host)") { made.list.withLock { $0.contains { $0.host == host } } }
        return made.list.withLock { $0.last { $0.host == host }!.transport }
    }

    /// Every frame sent to `host`, over every connection.
    private func sent(to host: String) async -> [String] {
        var all: [String] = []
        for transport in made.list.withLock({ $0.filter { $0.host == host }.map(\.transport) }) { all += await transport.sentLog }
        return all
    }

    /// The sheet's submit: save the form's record, wait for its server frame, then sign in.
    private func submit(_ form: inout ConnectForm) async throws -> (ServerSession, Task<SignInOutcome?, any Error>) {
        let session = try await store.save(form.saved(at: form.url!))
        await eventually("server frame") { session.server != nil && session.status == .signedOut }
        let submitted = form
        let store = store!
        return (session, Task { try await store.signIn(submitted, on: session) })
    }

    /// Answers the request with `id` on `host`'s connection once it is sent.
    private func answer(_ host: String, _ id: String, _ result: JSONValue) async {
        let socket = await transport(host)
        await eventually("\(id) sent to \(host)") { await socket.sentLog.contains { $0.contains(#""id":"\#(id)""#) } }
        await socket.deliver(["id": .string(id), "result": result])
    }

    /// A saved record at `url` with a pending email sign-in proposal of its own, by the sheet.
    private func proposed(at url: URL) async throws -> (ServerRecord, ConnectForm) {
        var form = ConnectForm(record: nil, mayWrite: false, prefill: nil)
        form.address = url.absoluteString
        form.method = .email
        form.email = "ada@example.com"
        let (session, sending) = try await submit(&form)
        let id = await lastID(url.host()!)
        await answer(url.host()!, id, [:])
        guard case .codeSent = try await sending.value else { throw ServerSession.Failure.notSignedIn }
        return (session.record, form)
    }

    /// The id of the last `method` request sent to `host`, once one is.
    private func lastID(_ host: String, _ method: String = "auth") async -> String {
        let socket = await transport(host)
        await eventually("\(method) sent to \(host)") { await socket.sentLog.contains { $0.contains(#""method":"\#(method)""#) } }
        let last = await socket.sentLog.last { $0.contains(#""method":"\#(method)""#) } ?? ""
        return last.firstMatch(of: /"id":"([^"]+)"/).map { String($0.1) } ?? "none"
    }

    private func refusal(_ sending: Task<SignInOutcome?, any Error>) async -> String? {
        do {
            _ = try await sending.value
            return nil
        } catch {
            return errorText(error)
        }
    }

    private func proposalState(for record: ServerRecord) -> String {
        let states = (1 ..< 40).map { "state\($0)" }
        return states.first { store.proposals.find($0, now: now)?.server == record.id }!
    }

    // MARK: Email sign-in on a new server

    func testANewServersCodeApprovesTheProposalItsFirstSubmitMade() async throws {
        let (record, proposedForm) = try await proposed(at: urlA)
        var form = proposedForm
        form.code = "418092"
        let (session, approving) = try await submit(&form)
        XCTAssertEqual(session.record.id, record.id, "the code goes to the session that proposed")
        XCTAssertEqual(store.records.count, 1, "no second record for the same sign-in")
        await eventually("the approval") { await self.sent(to: "a.example").filter { $0.contains(#""method":"auth""#) }.count == 2 }
        await answer("a.example", await lastID("a.example"), ["you": ["user_id": "ada", "name": "Ada"], "token": "st_1"])
        await answer("a.example", await lastID("a.example", "room_list"), ["joined": []])
        guard case .signedIn = try await approving.value else { return XCTFail("expected a sign-in") }
        let auths = await sent(to: "a.example").filter { $0.contains(#""method":"auth""#) }
        XCTAssertEqual(auths.count, 2)
        XCTAssertTrue(auths[1].contains(#""scheme":"email","token":"418092""#), auths[1])
        XCTAssertEqual(try tokens.token(for: record.id), "st_1")
    }

    // MARK: Links that name another server, or carry another proposal's state

    func testAnotherSessionsLinkPastedInTheCodeFieldNeverReachesThisServer() async throws {
        let (recordA, formA) = try await proposed(at: urlA)
        let (recordB, _) = try await proposed(at: urlB)
        var form = formA
        form.code = "https://link.apron.chat/#server=\(urlB.absoluteString)&token=TOKB&state=\(proposalState(for: recordB))"
        let session = try XCTUnwrap(store.session(for: recordA.id))
        let message = await refusal(Task { [store] in try await store!.signIn(form, on: session) })
        XCTAssertEqual(message, "Ladle didn’t use this sign-in link: it is for b.example/ws, not a.example/ws.")
        let toA = await sent(to: "a.example")
        XCTAssertFalse(toA.contains { $0.contains("TOKB") }, "B's token never goes to A")
    }

    func testALinkForAnotherServerWithoutStatePastedInTheCodeFieldNeverReachesThisServer() async throws {
        let (recordA, formA) = try await proposed(at: urlA)
        var form = formA
        form.code = "https://link.apron.chat/#server=\(urlB.absoluteString)&token=TOKB"
        let session = try XCTUnwrap(store.session(for: recordA.id))
        let message = await refusal(Task { [store] in try await store!.signIn(form, on: session) })
        XCTAssertEqual(message, "Ladle didn’t use this sign-in link: it is for b.example/ws, not a.example/ws.")
        let toA = await sent(to: "a.example")
        XCTAssertFalse(toA.contains { $0.contains("TOKB") })
    }

    func testALinkWithAnEncodedKeyIsReadAsTheLinkItIsWhereverItIsPasted() async throws {
        let (recordA, formA) = try await proposed(at: urlA)
        let session = try XCTUnwrap(store.session(for: recordA.id))
        var tokenForm = ConnectForm(record: recordA, mayWrite: true, prefill: nil)
        tokenForm.token = "https://link.apron.chat/#server=\(urlB.absoluteString)&%74oken=TOKB"
        XCTAssertEqual(tokenForm.otherServer, urlB, "the link names B, so A's sheet doesn't take its token")
        XCTAssertEqual(tokenForm.token, "")
        _ = try? await store.signIn(tokenForm, on: session)

        var codeForm = formA
        codeForm.code = "https://link.apron.chat/#server=\(urlB.absoluteString)&%74oken=TOKB"
        let message = await refusal(Task { [store] in try await store!.signIn(codeForm, on: session) })
        XCTAssertEqual(message, "Ladle didn’t use this sign-in link: it is for b.example/ws, not a.example/ws.")
        let toA = await sent(to: "a.example")
        XCTAssertFalse(toA.contains { $0.contains("TOKB") }, "B's token never goes to A")
    }

    func testAPastedLinksTokenStaysBoundToItsServerThroughWhitespaceAndAChangedAddress() async throws {
        var form = ConnectForm(record: nil, mayWrite: false, prefill: nil)
        form.accept("https://link.apron.chat/#server=\(urlA.absoluteString)&token=TOKA")
        XCTAssertEqual([form.address, form.token], [urlA.absoluteString, "TOKA"])
        form.token += " "
        form.address = urlB.absoluteString
        let (_, sending) = try await submit(&form)
        let message = await refusal(sending)
        XCTAssertEqual(message, "Ladle didn’t use this sign-in link: it is for a.example/ws, not b.example/ws.")
        let toB = await sent(to: "b.example")
        XCTAssertFalse(toB.contains { $0.contains("TOKA") }, "A's token never goes to B: \(toB)")
    }

    func testALinksTokenEndingInAnEncodedSpaceStaysBoundToItsServer() async throws {
        try await linkTokenStaysBound("%20")
    }

    func testALinksTokenEndingInAnEncodedTabStaysBoundToItsServer() async throws {
        try await linkTokenStaysBound("%09")
    }

    func testALinksTokenEndingInAnEncodedNewlineStaysBoundToItsServer() async throws {
        try await linkTokenStaysBound("%0A")
    }

    private func linkTokenStaysBound(_ tail: String) async throws {
        var form = ConnectForm(record: nil, mayWrite: false, prefill: nil)
        form.accept("https://link.apron.chat/#server=\(urlA.absoluteString)&token=TOKA\(tail)")
        XCTAssertEqual(form.token, "TOKA", "the token reads one way wherever it is read")
        form.address = urlB.absoluteString
        let (_, sending) = try await submit(&form)
        let message = await refusal(sending)
        XCTAssertEqual(message, "Ladle didn’t use this sign-in link: it is for a.example/ws, not b.example/ws.")
        let toB = await sent(to: "b.example")
        XCTAssertFalse(toB.contains { $0.contains("TOKA") }, "A's token never goes to B: \(toB)")
    }

    func testACodeFieldLinkWithoutAServerIsNotSentAsACode() async throws {
        let (recordA, formA) = try await proposed(at: urlA)
        var form = formA
        form.code = "https://link.apron.chat/#token=TOKB&state=zzz"
        let session = try XCTUnwrap(store.session(for: recordA.id))
        let message = await refusal(Task { [store] in try await store!.signIn(form, on: session) })
        XCTAssertEqual(message, "Ladle can’t read this sign-in link, so it didn’t use it. Type the code from the email instead.")
        let toA = await sent(to: "a.example")
        XCTAssertFalse(toA.contains { $0.contains("TOKB") })
    }

    func testAnotherProposalsStateOnALinkForThisServerIsDroppedFromTheTokenField() async throws {
        let (recordA, _) = try await proposed(at: urlA)
        let (recordB, _) = try await proposed(at: urlB)
        var form = ConnectForm(record: recordA, mayWrite: true, prefill: nil)
        form.token = "https://link.apron.chat/#server=\(urlA.absoluteString)&token=TOKB&state=\(proposalState(for: recordB))"
        XCTAssertEqual(form.method, .token)
        let session = try XCTUnwrap(store.session(for: recordA.id))
        let message = await refusal(Task { [store] in try await store!.signIn(form, on: session) })
        XCTAssertEqual(message, LinkRoute.otherServerWords)
        let toA = await sent(to: "a.example")
        XCTAssertFalse(toA.contains { $0.contains("TOKB") })
    }

    func testAnotherProposalsStateOnAScannedLinkIsDropped() async throws {
        let (recordA, _) = try await proposed(at: urlA)
        let (recordB, _) = try await proposed(at: urlB)
        var form = ConnectForm(record: recordA, mayWrite: true, prefill: nil)
        XCTAssertTrue(form.scan("https://link.apron.chat/#server=\(urlA.absoluteString)&token=TOKB&state=\(proposalState(for: recordB))"))
        let session = try XCTUnwrap(store.session(for: recordA.id))
        let message = await refusal(Task { [store] in try await store!.signIn(form, on: session) })
        XCTAssertEqual(message, LinkRoute.otherServerWords)
        let toA = await sent(to: "a.example")
        XCTAssertFalse(toA.contains { $0.contains("TOKB") })
    }

    func testAnotherProposalsStateOnALinkAddingANewServerIsDropped() async throws {
        let (recordB, _) = try await proposed(at: urlB)
        var form = ConnectForm(record: nil, mayWrite: false, prefill: nil)
        form.token = "https://link.apron.chat/#server=\(urlA.absoluteString)&token=TOKB&state=\(proposalState(for: recordB))"
        XCTAssertEqual(form.address, urlA.absoluteString)
        let (_, sending) = try await submit(&form)
        let message = await refusal(sending)
        XCTAssertEqual(message, LinkRoute.otherServerWords)
        let toA = await sent(to: "a.example")
        XCTAssertFalse(toA.contains { $0.contains("TOKB") })
    }

    func testATappedLinksTokenStaysWithItsServerWhenTheAddressIsEdited() async throws {
        var form = ConnectForm(record: nil, mayWrite: false, prefill: TokenPayload(token: "TOKB", server: urlB))
        XCTAssertEqual(form.address, urlB.absoluteString)
        form.address = urlA.absoluteString
        let (_, sending) = try await submit(&form)
        let message = await refusal(sending)
        XCTAssertEqual(message, "Ladle didn’t use this sign-in link: it is for b.example/ws, not a.example/ws.")
        let toA = await sent(to: "a.example")
        XCTAssertFalse(toA.contains { $0.contains("TOKB") })
    }

    func testAnAdditionsLinkDoesNotSignInOnTheConnectSheet() async throws {
        let (recordA, _) = try await proposed(at: urlA)
        store.proposals.remember(Proposal(kind: .addition, server: recordA.id, state: "add1", account: "ada", expires: now.addingTimeInterval(60)), now: now)
        var form = ConnectForm(record: recordA, mayWrite: true, prefill: nil)
        form.token = "https://link.apron.chat/#server=\(urlA.absoluteString)&token=TOKA&state=add1"
        let session = try XCTUnwrap(store.session(for: recordA.id))
        let message = await refusal(Task { [store] in try await store!.signIn(form, on: session) })
        XCTAssertEqual(message, "Ladle didn’t use this link here: it adds a way of signing in to an account. Open it where that account is signed in.")
        let toA = await sent(to: "a.example")
        XCTAssertFalse(toA.contains { $0.contains("TOKA") })
    }

    // MARK: Links this server may take

    func testThisSessionsOwnLinkContinuesItsProposalFromEitherField() async throws {
        for field in [ConnectForm.Method.email, .token] {
            let (recordA, formA) = try await proposed(at: urlA)
            let state = proposalState(for: recordA)
            let link = "https://link.apron.chat/#server=\(urlA.absoluteString)&token=TOKA&state=\(state)"
            var form = field == .email ? formA : ConnectForm(record: recordA, mayWrite: true, prefill: nil)
            if field == .email { form.code = link } else { form.token = link }
            let session = try XCTUnwrap(store.session(for: recordA.id))
            let signing = Task { [store] in try await store!.signIn(form, on: session) }
            await eventually("the link's auth") { await self.sent(to: "a.example").contains { $0.contains("TOKA") } }
            let auth = await sent(to: "a.example").last { $0.contains("TOKA") }!
            XCTAssertTrue(auth.contains(#""scheme":"email","token":"TOKA""#), "\(field): \(auth)")
            await answer("a.example", await lastID("a.example"), ["you": ["user_id": "ada", "name": "Ada"], "token": "st_a"])
            await answer("a.example", await lastID("a.example", "room_list"), ["joined": []])
            guard case .signedIn = try await signing.value else { return XCTFail("expected a sign-in") }
            XCTAssertNil(store.proposals.find(state, now: now), "approval uses the proposal up")
            await session.stop()
            await store.remove(recordA.id)
        }
    }

    func testALinkForThisServerWithoutAKnownStateSignsInAsAToken() async throws {
        var form = ConnectForm(record: nil, mayWrite: false, prefill: nil)
        form.token = "https://link.apron.chat/#server=\(urlA.absoluteString)&token=TOKA&state=another-device"
        let (_, signing) = try await submit(&form)
        await eventually("the link's auth") { await self.sent(to: "a.example").contains { $0.contains("TOKA") } }
        let auth = await sent(to: "a.example").last { $0.contains("TOKA") }!
        XCTAssertTrue(auth.contains(#""scheme":"token","token":"TOKA""#), auth)
        await answer("a.example", await lastID("a.example"), ["you": ["user_id": "ada", "name": "Ada"], "token": "st_a"])
        await answer("a.example", await lastID("a.example", "room_list"), ["joined": []])
        guard case .signedIn = try await signing.value else { return XCTFail("expected a sign-in") }
    }
}
