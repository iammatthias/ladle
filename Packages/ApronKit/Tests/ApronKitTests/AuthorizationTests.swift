import XCTest
@testable import ApronKit

/// The authorization request external sign-in and the passkey page share (§4.12.1, §4.12.2),
/// with apron-web's `authorization.test.ts` cases where it has them.
final class AuthorizationTests: XCTestCase {
    private func request(_ page: String, server: String = "wss://chat.example/ws", hints: AuthorizationHints = AuthorizationHints()) throws -> AuthorizationRequest {
        try AuthorizationRequest(external: External(url: URL(string: page)!), server: URL(string: server)!, client: .ladle,
                                 state: "s", verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk", hints: hints)
    }

    func testTheServersOriginComesFromItsAddress() {
        XCTAssertEqual(AuthorizationRequest.origin(of: URL(string: "wss://Chat.Example/ws")!), "https://chat.example")
        XCTAssertEqual(AuthorizationRequest.origin(of: URL(string: "wss://chat.example:8443/ws")!), "https://chat.example:8443")
        XCTAssertEqual(AuthorizationRequest.origin(of: URL(string: "ws://localhost:8080/ws")!), "http://localhost:8080")
        XCTAssertEqual(AuthorizationRequest.origin(of: URL(string: "ws://127.0.0.1:8080/")!), "http://127.0.0.1:8080")
        XCTAssertEqual(AuthorizationRequest.origin(of: URL(string: "ws://127.0.0.2:8080/ws")!), "http://127.0.0.2:8080")
        XCTAssertEqual(AuthorizationRequest.origin(of: URL(string: "ws://Dev.Localhost:8080/ws")!), "http://dev.localhost:8080")
        XCTAssertEqual(AuthorizationRequest.origin(of: URL(string: "ws://[::1]:8080/ws")!), "http://[::1]:8080")
        XCTAssertEqual(AuthorizationRequest.origin(of: URL(string: "ws://chat.example/ws")!), "https://chat.example", "only a loopback ws:// server calls itself http")
        XCTAssertNil(AuthorizationRequest.origin(of: URL(string: "https://chat.example/")!))
    }

    func testThePageKeepsItsQueryAndGetsPKCEStateAndResource() throws {
        let sent = try request("https://chat.example/oauth/authorize?scope=a+b&provider=git%2Bhub")
        XCTAssertEqual(sent.url.absoluteString, "https://chat.example/oauth/authorize?scope=a+b&provider=git%2Bhub&response_type=code&client_id=app.ladle.ios"
            + "&redirect_uri=app.ladle.ios%3A%2Fsigned-in&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256"
            + "&state=s&resource=https%3A%2F%2Fchat.example", "RFC 7636's S256 vector")
        XCTAssertEqual(sent.resource, "https://chat.example")
        XCTAssertEqual(sent.issuer, "https://chat.example", "without issuer, the server is its own")
        let replaced = try request("https://chat.example/authorize?client_id=evil&state=x&keep=1")
        XCTAssertEqual(URLComponents(url: replaced.url, resolvingAgainstBaseURL: false)?.queryItems?.filter { ["client_id", "state", "keep"].contains($0.name) },
                       [URLQueryItem(name: "keep", value: "1"), URLQueryItem(name: "client_id", value: "app.ladle.ios"), URLQueryItem(name: "state", value: "s")],
                       "this app's parameters replace any the server put there")
    }

    func testPasskeyPageHintsGoOnlyWhenKnown() throws {
        func query(_ hints: AuthorizationHints) throws -> [String: String] {
            let items = URLComponents(url: try request("https://chat.example/passkey?action=login", hints: hints).url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        }
        let hinted = try query(AuthorizationHints(loginHint: "ada", rpIDLast: "chat.example"))
        XCTAssertEqual(hinted["login_hint"], "ada")
        XCTAssertEqual(hinted["rp_id_last"], "chat.example")
        XCTAssertEqual(hinted["action"], "login")
        let one = try query(AuthorizationHints(rpIDLast: "example"))
        XCTAssertEqual(one["rp_id_last"], "example")
        XCTAssertNil(one["login_hint"])
        for hints in [AuthorizationHints(), AuthorizationHints(loginHint: "", rpIDLast: "")] {
            let none = try query(hints)
            XCTAssertNil(none["login_hint"])
            XCTAssertNil(none["rp_id_last"])
        }
    }

    func testOnlyASecurePageOpens() {
        XCTAssertNotNil(External(["url": "https://chat.example/sso?p=Qm7x"]))
        XCTAssertNotNil(External(["url": "http://127.0.0.1:8080/sso"]))
        XCTAssertNotNil(External(["url": "http://localhost:8080/sso"]))
        XCTAssertNotNil(External(["url": "http://127.0.0.2:8080/sso"]), "all of 127.0.0.0/8 is loopback")
        XCTAssertNotNil(External(["url": "http://dev.localhost:8080/sso"]), "so is a name under localhost")
        XCTAssertNotNil(External(["url": "http://[::1]:8080/sso"]))
        XCTAssertNil(External(["url": "http://localhost.evil.example/sso"]))
        XCTAssertNil(External(["url": "http://127.0.0.1.evil.example/sso"]))
        XCTAssertNil(External(["url": "http://128.0.0.1/sso"]))
        XCTAssertNil(External(["url": "http://127.0.0.256/sso"]))
        XCTAssertNil(External(["url": "http://chat.example/sso"]))
        XCTAssertNil(External(["url": "javascript:alert(1)"]))
        XCTAssertNil(External(["url": "/relative"]))
        XCTAssertNil(External(nil))
        XCTAssertEqual(External(["url": "https://chat.example/a", "issuer": "https://login.example"])?.issuer, "https://login.example")
    }

    func testTheRedemptionRepeatsWhatWasSent() throws {
        let sent = try request("https://chat.example/oauth/authorize")
        XCTAssertEqual(try sent.redemption(from: URL(string: "app.ladle.ios:/signed-in?code=Hk41x9&state=s&iss=https%3A%2F%2Fchat.example")!),
                       CodeRedemption(code: "Hk41x9", codeVerifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
                                      redirectURI: "app.ladle.ios:/signed-in", clientID: "app.ladle.ios"))
        XCTAssertThrowsError(try sent.redemption(from: URL(string: "app.ladle.ios:/signed-in?error=access_denied&state=other")!)) {
            XCTAssertEqual($0 as? AuthorizationError, .otherState, "state is checked before the page's error")
        }
        XCTAssertEqual(AuthorizationClient.ladle.callbackScheme, "app.ladle.ios")
    }
}
