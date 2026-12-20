import Foundation

/// One `auth` request a user can make (§3.2, §4.11, §4.12). Email sign-in is two requests: a
/// proposal, then approval with the code the server mailed, which works only on the connection
/// that proposed (§4.11.2), or with the token of the link that came back, which works on any
/// connection not signed in. External sign-in is a begin, the server's page, then the code that
/// page came back with (`Authorization`). Passkeys are a ceremony of their own (`usePasskey`).
public enum SignIn: Hashable, Sendable {
    /// A bearer token from another client, such as one `/invite-bot` issued (§3.2.1).
    case token(String)
    /// A sign-up invite (`/invite` on Cloudflare's demo, an `apron_join_` token): it creates an
    /// account named `name`, and the result carries that account's own token, which is saved.
    case signUp(invite: String, name: String)
    case guest(name: String?)
    case emailProposal(address: String)
    case emailCode(String)
    /// Asks for the server's sign-in page (§4.12.1), by the `ext:auth_external` way chosen.
    case externalBegin(prefer: String?)
    /// The code the page came back with (§4.12.2).
    case externalCode(CodeRedemption)
    /// The token of a link with the `state` of this device's own email proposal (§4.11.2).
    case ownLink(String)
    /// The token of any other sign-in link, once the user confirmed it: presented as `token`
    /// (link.apron.chat SPEC §2.1), and remembered as `link`, an email or external sign-in.
    case link(String)

    public var scheme: String {
        switch self {
        case .token, .signUp, .link: "token"
        case .guest: "guest"
        case .emailProposal, .emailCode, .ownLink: "email"
        case .externalBegin, .externalCode: "external"
        }
    }

    /// How the account signed in, as saved: `link` for a confirmed link, which doesn't say.
    public var method: String {
        if case .link = self { return "link" }
        return scheme
    }

    /// Whether a successful reply carries `you`. A proposal or a begin authenticates nothing
    /// (§4.11.1, §4.12.1).
    public var authenticates: Bool {
        switch self {
        case .emailProposal, .externalBegin: false
        default: true
        }
    }

    /// The token to resume with when the result carries none: a bearer token stays the one
    /// (§3.2.1).
    public var presentedToken: String? {
        switch self {
        case .token(let token), .link(let token): token
        default: nil
        }
    }

    /// Whether the sign-in is an account's, past the welcome (apron-web's `dropWelcomes`): a
    /// code or a link.
    public var registers: Bool {
        switch self {
        case .emailCode, .externalCode, .ownLink, .link: true
        default: false
        }
    }

    /// An email proposal carries a `state`, which is remembered (§4.11.1).
    public var proposes: Bool {
        if case .emailProposal = self { return true }
        return false
    }

    /// The `auth` params. `state` goes only on a proposal (§4.11.1).
    public func params(agent: String, state: String) -> JSONValue {
        var params: [String: JSONValue] = ["scheme": .string(scheme), "agent": .string(agent)]
        switch self {
        case .token(let token): params["token"] = .string(token)
        case .signUp(let invite, let name):
            params["token"] = .string(invite)
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { params["name"] = .string(trimmed) }
        case .guest(let name): if let name, !name.isEmpty { params["name"] = .string(name) }
        case .emailProposal(let address):
            params["email"] = .string(address)
            params["state"] = .string(state)
        case .emailCode(let code), .ownLink(let code), .link(let code):
            params["token"] = .string(code)
        case .externalBegin(let prefer):
            params.merge(Self.externalBeginParams(prefer: prefer)) { _, begin in begin }
        case .externalCode(let redemption):
            params.merge(redemption.params) { _, code in code }
        }
        return .object(params)
    }
}

extension SignIn {
    /// An external begin (§4.12.1), with the `ext:auth_external` way chosen where the server
    /// lists ways.
    static func externalBeginParams(prefer: String?) -> [String: JSONValue] {
        var params: [String: JSONValue] = ["scheme": "external"]
        if let prefer { params["ext"] = ["auth_external": ["prefer": .string(prefer)]] }
        return params
    }

    /// Whether a token is a sign-up invite, which creates an account rather than signing in to one.
    public static func isSignUpInvite(_ token: String) -> Bool { token.hasPrefix("apron_join_") }
}

public enum SignInOutcome: Hashable, Sendable {
    case signedIn(UserObject)
    /// The server mailed a code; approve it with `.emailCode` on the same connection.
    case codeSent(to: String)
    /// The server's sign-in page to open, then `finish` with where it came back to (§4.12.2).
    case authorize(Authorization)
}

/// A token as a user pastes or scans it: the bare token, or a sign-in link (link.apron.chat SPEC
/// §2.1) whose `token` key holds it, such as `https://link.apron.chat/#server=wss://chat.example/ws&token=…`.
/// An `apron:` URI never carries one (`ApronLink`).
public struct TokenPayload: Hashable, Sendable {
    public var token: String
    /// The link's `server`, when it named one.
    public var server: URL?

    public init(token: String, server: URL? = nil) {
        self.token = token
        self.server = server
    }

    public init?(parsing text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let link = ApronLink(trimmed) {
            guard let token = link.token else { return nil }
            self.init(token: token, server: link.server)
            return
        }
        guard OpaqueID.isValid(trimmed), !trimmed.lowercased().hasPrefix("apron:"), !trimmed.lowercased().hasPrefix("https://") else { return nil }
        self.init(token: trimmed)
    }
}

/// Text given where a credential goes, read once, as `ApronLink` reads it: keys are decoded, so
/// no literal such as `token=` decides it. A link's token goes only through the checks on the
/// server it names, and text that looks like a link but isn't one Ladle reads goes nowhere.
public enum SignInText: Hashable, Sendable {
    case text(String)
    case link(ApronLink)
    case unreadableLink

    /// Nil for blank text.
    public init?(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let link = ApronLink(text) {
            self = link.token == nil ? .unreadableLink : .link(link)
            return
        }
        let lowered = text.lowercased()
        let linkLike = lowered.hasPrefix("apron:") || lowered.hasPrefix("https://") || lowered.hasPrefix("http://")
            || lowered.contains("link.apron.chat") || (lowered.removingPercentEncoding ?? lowered).contains("token=")
        self = linkLike ? .unreadableLink : .text(text)
    }

    public var isLink: Bool {
        if case .text = self { return false }
        return true
    }
}

/// What a scanned or pasted sign-in fills in on the Connect sheet, which never signs in by itself
/// (link.apron.chat SPEC §6). `signingInTo` is the saved server the sheet signs in to, or nil
/// when it adds one; a link may name a new server only then.
public enum SignInFill: Hashable, Sendable {
    case serverAndToken(server: URL, token: String)
    case token(String)
    /// A link for a server other than the saved one the sheet signs in to.
    case otherServer(URL)

    /// Nil when the text is neither a token nor a sign-in link. A token is opaque, so any other
    /// URI (a web page, `WIFI:…`, `mailto:…`) would otherwise pass as a bare one.
    public init?(_ text: String, signingInTo current: URL?) {
        guard let payload = TokenPayload(parsing: text) else { return nil }
        if payload.server == nil, payload.token.prefixMatch(of: /[A-Za-z][A-Za-z0-9+.\-]*:/) != nil { return nil }
        switch (payload.server, current) {
        case (nil, _): self = .token(payload.token)
        case (let server?, nil): self = .serverAndToken(server: server, token: payload.token)
        case (let server?, let current?): self = server == current ? .token(payload.token) : .otherServer(server)
        }
    }
}
