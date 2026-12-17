import CryptoKit
import Foundation

/// A sign-in page a begin result names (§4.12.1): external sign-in's, or a passkey page's
/// (§4.10.1). `url` is an absolute `https` URL, or `http` on a loopback host; anything else,
/// such as `javascript:…`, is refused.
public struct External: Hashable, Sendable {
    public var url: URL
    /// The authorization server of `url`; nil means the server is its own.
    public var issuer: String?

    public init?(_ value: JSONValue?) {
        guard let text = value?["url"]?.stringValue, let url = URL(string: text), Self.accepts(url) else { return nil }
        self.url = url
        issuer = value?["issuer"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
    }

    public init(url: URL, issuer: String? = nil) {
        self.url = url
        self.issuer = issuer
    }

    static func accepts(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased(), !host.isEmpty else { return false }
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return Loopback.contains(host)
        default: return false
        }
    }
}

/// A loopback host (`schema/apron.schema.json`'s `External.url`): `localhost` or a name under
/// it, `127.0.0.0/8`, or `[::1]`.
enum Loopback {
    static func contains(_ host: String) -> Bool {
        let bare = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if bare == "localhost" || bare.hasSuffix(".localhost") || bare == "::1" { return true }
        let octets = bare.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets[0] == "127" && octets.allSatisfy { UInt8($0) != nil }
    }
}

/// What this app sends as itself (§4.12.2): its `client_id`, and where the page sends the user
/// back. A redirect scheme needs a `.`, as §4.12.3 lets servers refuse any other.
public struct AuthorizationClient: Hashable, Sendable {
    public var clientID: String
    public var redirectURI: String

    public init(clientID: String, redirectURI: String) {
        self.clientID = clientID
        self.redirectURI = redirectURI
    }

    /// The bundle ID, and a redirect in its own scheme, as `recipes/native_passkeys.md` step 3.
    public static let ladle = AuthorizationClient(clientID: "app.ladle.ios", redirectURI: "app.ladle.ios:/signed-in")

    /// The scheme `ASWebAuthenticationSession` waits for.
    public var callbackScheme: String { URL(string: redirectURI)?.scheme ?? "" }
}

/// Hints for a passkey page (§4.10.1), not in the protocol: a convention with apron-web and
/// Apron's own server, whose page may order the RP IDs it asks for by them. Other servers ignore
/// parameters they don't know. Each is sent only when known.
public struct AuthorizationHints: Hashable, Sendable {
    /// The `user_id` last signed in to the server here, for a login.
    public var loginHint: String?
    /// The RP ID of a login ceremony here that just ended without a credential, to try last.
    public var rpIDLast: String?

    public init(loginHint: String? = nil, rpIDLast: String? = nil) {
        self.loginHint = loginHint
        self.rpIDLast = rpIDLast
    }
}

/// Why the page's answer can't be used, in the words the app shows.
public enum AuthorizationError: Error, Hashable, Sendable {
    /// The begin named no page Ladle will open.
    case badPage
    /// The user declined on the page (`error=access_denied`), which is no failure.
    case declined
    /// The answer carries another request's `state`: maybe someone else's code.
    case otherState
    /// The answer names another authorization server than the one asked (RFC 9207).
    case otherIssuer(String)
    case failed(String?)

    public var message: String {
        switch self {
        case .badPage: "The server’s sign-in page isn’t a secure web address, so Ladle won’t open it."
        case .declined: "Cancelled."
        case .otherState: "That sign-in came back for another request, so Ladle didn’t use it. Try again."
        case .otherIssuer(let issuer): "That sign-in came back from \(issuer), not this server’s sign-in page, so Ladle didn’t use it. Try again."
        case .failed(let detail): "The sign-in page couldn’t sign you in\(detail.map { " (\($0))" } ?? ""). Try again."
        }
    }
}

/// The code and what proves it is this app's (§4.12.2), for the `auth` that redeems it.
public struct CodeRedemption: Hashable, Sendable {
    public var code: String
    public var codeVerifier: String
    public var redirectURI: String
    public var clientID: String

    var params: [String: JSONValue] {
        ["code": .string(code), "code_verifier": .string(codeVerifier), "redirect_uri": .string(redirectURI), "client_id": .string(clientID)]
    }
}

/// One authorization request, as sent (§4.12.2, OAuth 2.1 with PKCE): what opens the page, and
/// what checks its answer and redeems the code. The verifier and `state` stay in memory.
public struct AuthorizationRequest: Hashable, Sendable {
    /// The page with this app's parameters added.
    public let url: URL
    public let state: String
    let codeVerifier: String
    public let client: AuthorizationClient
    /// The server's origin, which a code is bound to.
    public let resource: String
    /// The `iss` the answer may carry: the page's authorization server, else the server's origin.
    public let issuer: String

    /// `resource` comes from `server`, the address this app connected to, never from anything
    /// the server said (§4.12.2).
    public init(external: External, server: URL, client: AuthorizationClient, state: String, verifier: String,
                hints: AuthorizationHints = AuthorizationHints()) throws {
        guard let resource = Self.origin(of: server) else { throw AuthorizationError.badPage }
        let challenge = Base64URL.encode(Data(SHA256.hash(data: Data(verifier.utf8))))
        var added: [(String, String)] = [
            ("response_type", "code"), ("client_id", client.clientID), ("redirect_uri", client.redirectURI),
            ("code_challenge", challenge), ("code_challenge_method", "S256"), ("state", state), ("resource", resource),
        ]
        if let hint = hints.loginHint, !hint.isEmpty { added.append(("login_hint", hint)) }
        if let last = hints.rpIDLast, !last.isEmpty { added.append(("rp_id_last", last)) }
        guard let url = Self.adding(added, to: external.url) else { throw AuthorizationError.badPage }
        self.url = url
        self.state = state
        codeVerifier = verifier
        self.client = client
        self.resource = resource
        issuer = external.issuer ?? resource
    }

    /// §4.12.1: `https://` plus the host and any port of the server's address; `http://` for a
    /// `ws://` address on a loopback host.
    public static func origin(of server: URL) -> String? {
        guard let scheme = server.scheme?.lowercased(), ["ws", "wss"].contains(scheme), let host = server.host(percentEncoded: true), !host.isEmpty
        else { return nil }
        let web = scheme == "ws" && Loopback.contains(host) ? "http" : "https"
        let shown = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return "\(web)://\(shown.lowercased())\(server.port.map { ":\($0)" } ?? "")"
    }

    /// The page's own query exactly as sent, then this app's parameters (recipe step 5: decoding
    /// and encoding it again can turn a `+` for a space into `%2B`). A parameter of this app's in
    /// the server's query is left out, which §4.12.1 says never happens.
    private static func adding(_ added: [(String, String)], to page: URL) -> URL? {
        guard var parts = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return nil }
        let ours = Set(added.map(\.0))
        let kept = (parts.percentEncodedQuery ?? "").split(separator: "&", omittingEmptySubsequences: true).filter { item in
            let name = item.split(separator: "=", maxSplits: 1).first.map(String.init) ?? ""
            return !ours.contains(name.removingPercentEncoding ?? name)
        }
        let encoded = added.map { "\($0.0)=\(encode($0.1))" }
        parts.percentEncodedQuery = (kept.map(String.init) + encoded).joined(separator: "&")
        return parts.url
    }

    private static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? value
    }

    /// The redemption for the URL the page sent the user back to (`?code=…&state=…&iss=…`, or
    /// `?error=…&state=…`): only with this request's `state` (§4.12.2), checked first, then the
    /// page's error, then `iss` where the page sent one (RFC 9207). An answer without `iss` is
    /// taken, as `state` already ties it to this request and §4.12 makes it optional for a client
    /// that redeems on its connection.
    public func redemption(from returned: URL) throws -> CodeRedemption {
        let items = URLComponents(url: returned, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        guard value("state") == state else { throw AuthorizationError.otherState }
        if let error = value("error") {
            if error == "access_denied" { throw AuthorizationError.declined }
            throw AuthorizationError.failed(value("error_description") ?? error)
        }
        if let iss = value("iss"), iss != issuer { throw AuthorizationError.otherIssuer(iss) }
        guard let code = value("code") else { throw AuthorizationError.failed(nil) }
        return CodeRedemption(code: code, codeVerifier: codeVerifier, redirectURI: client.redirectURI, clientID: client.clientID)
    }
}
