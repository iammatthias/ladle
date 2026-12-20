import Foundation

/// The Connect sheet's form, as apron-web's ConnectScreen: a server's address, name and origin,
/// how to sign in (a passkey, a token, email, the server's sign-in page or guest) and that
/// method's fields. Opened for a saved server it signs in again and can change the name and
/// origin. A scanned, pasted or tapped sign-in fills in the address and the token together;
/// nothing connects until the user submits (link.apron.chat SPEC §6).
public struct ConnectForm: Sendable {
    public enum Method: String, CaseIterable, Identifiable, Sendable {
        case passkey = "Passkey", token = "Token", email = "Email", external = "External", guest = "Guest"
        public var id: String { rawValue }
        public var scheme: String { self == .passkey ? "webauthn" : rawValue.lowercased() }

        /// The method for an `auth` scheme, or for how an account signed in.
        public init?(scheme: String) {
            guard let method = Self.allCases.first(where: { $0.scheme == scheme }) else { return nil }
            self = method
        }
    }

    /// On Passkey, where passkeys both sign in and create accounts: which one (apron-web's
    /// `passkeyMode`, Sign In by default). Never guessed.
    public var passkeyMode = PasskeyAction.login
    /// The display name of an account a passkey creates.
    public var displayName = ""

    /// The saved server being signed in to again; nil to add one.
    public let record: ServerRecord?
    /// The address the user typed: `ws://` or `wss://`. Setting it moves an origin that followed
    /// the old address to the new one's.
    public var address = "" {
        didSet {
            let previous = Self.url(from: oldValue).map(ServerRecord.defaultOrigin(for:)) ?? ""
            guard origin.isEmpty || origin == previous else { return }
            origin = url.map(ServerRecord.defaultOrigin(for:)) ?? ""
        }
    }
    public var label = ""
    public var origin = ""
    public var method = Method.token
    /// The `ext:auth_external` way picked, by its id, while `method` is External.
    public var externalOption: String?
    /// Typed or pasted. A pasted sign-in link fills the form in (`accept(_:)`).
    public var token = "" {
        didSet {
            if case .link? = SignInText(token) { accept(token) } else if !token.isEmpty { otherServer = nil }
        }
    }
    public var email = ""
    public var code = ""
    /// The name of the account a sign-up invite creates.
    public var accountName = ""
    /// The token a scan, paste or link filled in, while the field still holds it.
    public private(set) var receivedToken: String?
    /// The sign-in link a scan or paste filled `receivedToken` from: its `server` and `state`
    /// decide where the token may go (§4.11.2).
    private var receivedLink: ApronLink?
    /// The record a submit saved while adding a server, which the next submit saves again (the
    /// code after Send Code goes on the session that proposed), while its address and origin stay.
    private var added: ServerRecord?
    /// A sign-in link for a server other than the saved one.
    public private(set) var otherServer: URL?

    /// The form for `record`, or for a new server with `record` nil, with what a link filled in.
    /// A saved server signs in again by its last method, unless that was a guest the server now
    /// lets only read (`mayWrite` false). `like` is a saved record on the server a new account is
    /// added to: its address, name and origin start the form, and a new record is saved.
    public init(record: ServerRecord?, mayWrite: Bool, prefill: TokenPayload?, like: ServerRecord? = nil) {
        self.record = record
        if let record {
            address = record.url.absoluteString
            label = record.label
            origin = record.origin
            if let scheme = record.account?.scheme, let saved = Method(scheme: scheme), saved != .guest || mayWrite {
                method = saved
            }
        } else if let like {
            address = like.url.absoluteString
            label = like.label
            origin = like.origin
        }
        if let prefill { accept(prefill) }
    }

    /// The line under the address when the server is saved already, naming who is on it: adding
    /// it again adds another account there, not a second copy of the one. Nil with no one saved.
    public static func sameServerNote(accounts: [String]) -> String? {
        guard let first = accounts.first else { return nil }
        let who = accounts.count == 1 ? first : accounts.dropLast().joined(separator: ", ") + " and " + accounts[accounts.count - 1]
        return "Already in Ladle as \(who). Connecting adds another account on this server."
    }

    public static func url(from address: String) -> URL? {
        guard let url = URL(string: address.trimmingCharacters(in: .whitespaces)),
              ["ws", "wss"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil
        else { return nil }
        return url
    }

    public var url: URL? { Self.url(from: address) }

    /// What every server can be asked before it says what it offers.
    static let basic: [Method] = [.token, .email, .guest]

    /// The methods `server` offers, in its order (`auth`, then the rest of `signup`), once it has
    /// said; token, email and guest until then, or when it names none Ladle knows.
    public static func methods(offered server: ServerInfo?) -> [Method] {
        guard let server else { return basic }
        var known: [Method] = []
        for scheme in server.auth + (server.signup ?? []) {
            if let method = Method(scheme: scheme), !known.contains(method) { known.append(method) }
        }
        return known.isEmpty ? basic : known
    }

    /// Whether the scheme only signs in, only creates accounts, or both, as apron-web's `schemeUse`.
    public static func use(of method: Method, offered server: ServerInfo?) -> (signIn: Bool, signUp: Bool) {
        guard let server else { return (true, true) }
        return (server.auth.contains(method.scheme), (server.signup ?? server.auth).contains(method.scheme))
    }

    /// The passkey action that runs: the one chosen, unless the server lets passkeys do only the
    /// other (apron-web's `passkeyMode`).
    public func passkeyAction(offered server: ServerInfo?) -> PasskeyAction {
        let use = Self.use(of: .passkey, offered: server)
        if !use.signIn { return .register }
        if !use.signUp { return .login }
        return passkeyMode
    }

    /// Keeps the method among those offered, else takes the first.
    public mutating func offer(_ methods: [Method]) {
        if !methods.contains(method), let first = methods.first { method = first }
    }

    public var tokenReceived: Bool { method == .token && receivedToken == token }

    /// An `apron_join_` token: it creates an account, named as the user asks.
    public var isSignUpInvite: Bool { TokenPayload(parsing: token).map { SignIn.isSignUpInvite($0.token) } ?? false }

    /// The submit button's word, with `pendingEmail` the address a code was sent to.
    public func submitLabel(pendingEmail: String?, offered server: ServerInfo? = nil) -> String {
        switch method {
        case .email where pendingEmail == nil: "Send Code"
        case .token where isSignUpInvite: "Create Account"
        case .passkey: passkeyAction(offered: server) == .register ? "Create Account" : "Sign In"
        case .external: "Continue"
        default: record == nil ? "Connect" : "Sign In"
        }
    }

    public func canSubmit(pendingEmail: String?) -> Bool {
        guard url != nil else { return false }
        switch method {
        case .token: return TokenPayload(parsing: token) != nil
        case .email: return pendingEmail == nil ? email.contains("@") : !code.isEmpty
        case .passkey, .guest, .external: return true
        }
    }

    /// A sign-in link whose token the submit would send: the one a scan or paste filled the
    /// token field from, while the field still holds its token, or one pasted in the code field.
    public enum PastedLink: Hashable, Sendable {
        case link(ApronLink)
        /// Code-field text with a `token=` that is no link Ladle reads, such as one without
        /// `server`, which would otherwise go to the server as a code.
        case unreadable
    }

    /// The link the submit would send the token of, with `pendingEmail` the address a code was
    /// sent to; nil when it sends no link's token.
    public func pastedLink(pendingEmail: String?) -> PastedLink? {
        switch method {
        case .token:
            // The token is read trimmed (`TokenPayload`), so it is compared trimmed: a space
            // typed after it doesn't free it from the server its link named.
            if let receivedLink, receivedToken == token.trimmingCharacters(in: .whitespacesAndNewlines) { return .link(receivedLink) }
            return Self.pasted(token)
        case .email:
            return pendingEmail == nil ? nil : Self.pasted(code)
        case .passkey, .external, .guest:
            return nil
        }
    }

    private static func pasted(_ text: String) -> PastedLink? {
        switch SignInText(text) {
        case .link(let link)?: .link(link)
        case .unreadableLink?: .unreadable
        case .text?, nil: nil
        }
    }

    /// Pasted or typed text: a sign-in fills in, anything else lands in the token field as typed.
    public mutating func accept(_ text: String) {
        if !take(text), token != text { token = text }
    }

    /// A scanned QR code: a sign-in fills in; false for anything else, which the scanner skips.
    public mutating func scan(_ text: String) -> Bool { take(text) }

    /// Fills in a scanned or pasted sign-in, keeping the link it came in.
    private mutating func take(_ text: String) -> Bool {
        guard let fill = SignInFill(text, signingInTo: record?.url) else { return false }
        apply(fill)
        receivedLink = ApronLink(text.trimmingCharacters(in: .whitespacesAndNewlines))
        return true
    }

    /// A link that opened Ladle, which may name a server with no token. Its token stays bound to
    /// the server it names, whatever the address is edited to.
    public mutating func accept(_ payload: TokenPayload) {
        if let server = payload.server, record == nil { address = server.absoluteString }
        guard !payload.token.isEmpty else { return }
        apply(.token(payload.token))
        receivedLink = payload.server.map { server in
            var link = ApronLink(server: server)
            link.token = payload.token
            return link
        }
    }

    /// A scanned or pasted sign-in.
    private mutating func apply(_ fill: SignInFill) {
        otherServer = nil
        receivedLink = nil
        switch fill {
        case .serverAndToken(let server, let token):
            address = server.absoluteString
            apply(.token(token))
        case .token(let token):
            receivedToken = token
            self.token = token
            method = .token
        case .otherServer(let server):
            token = ""
            otherServer = server
            method = .token
        }
    }

    /// The `auth` to send. With `pendingEmail`, the email method sends the code, or the link
    /// from the email when that was pasted. The external method begins, by the way picked
    /// (`ext:auth_external`). A passkey is a ceremony, not one `auth`: nil.
    public func signIn(pendingEmail: String?) -> SignIn? {
        switch method {
        case .passkey:
            return nil
        case .external:
            return .externalBegin(prefer: externalOption)
        case .token:
            guard let payload = TokenPayload(parsing: token) else { return nil }
            return SignIn.isSignUpInvite(payload.token) ? .signUp(invite: payload.token, name: accountName) : .token(payload.token)
        case .email:
            if pendingEmail == nil { return .emailProposal(address: email.trimmingCharacters(in: .whitespaces)) }
            switch SignInText(code) {
            case .link(let link)?: return link.token.map(SignIn.token)
            case .unreadableLink?: return nil
            case .text(let code)?: return .emailCode(code)
            case nil: return .emailCode("")
            }
        case .guest:
            return .guest(name: nil)
        }
    }

    /// The server to save: the saved record at its own address, else a new one, at `url` with the
    /// name and origin given, each defaulting from the address when left empty. A saved record
    /// given another address is another server, added beside it (`SessionStore.save`). Adding, a
    /// second submit at the same address and origin saves the first one's record again, so its
    /// session takes the code its proposal asked for (§4.11.2); a new address or origin is a new
    /// record.
    public mutating func saved(at url: URL) -> ServerRecord {
        let name = label.trimmingCharacters(in: .whitespaces)
        let trimmedOrigin = origin.trimmingCharacters(in: .whitespaces)
        let origin = trimmedOrigin.isEmpty ? ServerRecord.defaultOrigin(for: url) : trimmedOrigin
        var saved = record.flatMap { $0.url == url ? $0 : nil } ?? added.flatMap { $0.url == url && $0.origin == origin ? $0 : nil }
            ?? ServerRecord(url: url)
        saved.label = name.isEmpty ? ServerRecord.defaultLabel(for: url) : name
        saved.origin = origin
        if saved.id != record?.id { added = saved }
        return saved
    }
}

/// What the Connect sheet does with a sign-in link (`SessionStore.linkUse`).
public enum LinkUse: Hashable, Sendable {
    /// Continues this device's own proposal on the session signing in.
    case proposal(Proposal, token: String)
    /// Presents the link's token as a bearer token.
    case present
    /// Sends nothing, for the reason given.
    case refused(String)
}

/// Why the Connect sheet didn't use a sign-in link it was given, in the words it shows.
public struct SignInLinkRefused: Error, Hashable, Sendable {
    public let message: String

    static let unreadable = "Ladle can’t read this sign-in link, so it didn’t use it. Type the code from the email instead."
    static let addition = "Ladle didn’t use this link here: it adds a way of signing in to an account. Open it where that account is signed in."
}

extension SessionStore {
    /// The Connect sheet's sign-in on `session`, for every method but a passkey, which is a
    /// ceremony (`ServerSession.usePasskey`). Nil when the form has nothing to send.
    /// A sign-in link's token goes first through `linkUse`.
    public func signIn(_ form: ConnectForm, on session: ServerSession) async throws -> SignInOutcome? {
        switch form.pastedLink(pendingEmail: session.pendingEmail) {
        case nil:
            break
        case .unreadable:
            throw SignInLinkRefused(message: SignInLinkRefused.unreadable)
        case .link(let link):
            switch linkUse(link, on: session.record) {
            case .proposal(let proposal, let token): return try await session.signIn(link: token, proposal: proposal)
            case .present: break
            case .refused(let words): throw SignInLinkRefused(message: words)
            }
        }
        guard let signIn = form.signIn(pendingEmail: session.pendingEmail) else { return nil }
        return try await session.signIn(signIn)
    }

    /// What signing in to `record` does with a sign-in link the user gave the Connect sheet: its
    /// token goes only to the server the link names (§3.2.1), and a link with the `state` of this
    /// device's proposal continues it, only from the server proposed to (§4.11.2). Any other
    /// link's token is presented as a bearer token, the user having submitted it.
    public func linkUse(_ link: ApronLink, on record: ServerRecord) -> LinkUse {
        guard let server = link.server, link.token != nil else { return .refused(SignInLinkRefused.unreadable) }
        guard server == record.url else {
            return .refused("Ladle didn’t use this sign-in link: it is for \(ServerRecord.defaultLabel(for: server)), not \(ServerRecord.defaultLabel(for: record.url)).")
        }
        switch LinkRoute(link, records: records, proposal: proposals.find(link.state, now: environment.now())) {
        case .proposal(let proposal, let token):
            return proposal.kind == .signIn ? .proposal(proposal, token: token) : .refused(SignInLinkRefused.addition)
        case .dropped(let words):
            return .refused(words)
        case .signIn, .chooseAccount, .addServer, .place, nil:
            return .present
        }
    }
}
