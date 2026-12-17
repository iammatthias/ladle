import Foundation

/// A sign-in that goes on through a page of the server (§4.12, OAuth 2.1 with PKCE): the app
/// opens `request.url` in a sign-in session, then hands the URL the page came back to to
/// `ServerSession.finish(_:returnedTo:)`, which redeems the code for `purpose`.
public struct Authorization: Hashable, Sendable {
    public enum Purpose: Hashable, Sendable {
        /// External sign-in, on a connection not signed in.
        case signIn
        /// An external identity added to `account`, on the connection signed in to it.
        case addExternal(account: String)
        /// A passkey ceremony on the server's passkey page (§4.10.1), finished with its begin's
        /// action: a login on any connection, a registration only on the one signed in to
        /// `account`. `since` is when the page last worked, where that sent the sign-in there.
        case passkey(PasskeyAction, account: String?, since: Date?)
    }

    public let purpose: Purpose
    public let request: AuthorizationRequest
}

/// External sign-in and additions (§4.12), as apron-web's `authorization.ts`.
extension ServerSession {
    /// A begin result's page as a request of this app's.
    func authorization(_ result: JSONValue, for purpose: Authorization.Purpose) throws -> Authorization {
        guard let external = External(result["external"]) else { throw AuthorizationError.badPage }
        return try authorization(external, for: purpose)
    }

    /// `external` as a request of this app's, with a fresh `state` and verifier.
    func authorization(_ external: External, for purpose: Authorization.Purpose, hints: AuthorizationHints = AuthorizationHints()) throws -> Authorization {
        let request = try AuthorizationRequest(external: external, server: record.url, client: environment.authorizationClient,
                                               state: environment.makeState(), verifier: environment.makeState(), hints: hints)
        return Authorization(purpose: purpose, request: request)
    }

    /// Begins adding an external identity to the signed-in account (§4.12.4), on this
    /// connection: the page to open, whose code adds it only here.
    public func beginExternalAddition(prefer: String? = nil) async throws -> Authorization {
        guard status == .signedIn, let you else { throw Failure.notSignedIn }
        guard server?.auth.contains("external") == true else {
            throw PasskeyError.failed("This server does not sign in with an external page, so none can be added")
        }
        var params = SignIn.externalBeginParams(prefer: prefer)
        params["agent"] = .string(environment.agent)
        return try authorization(try await request("auth", .object(params)), for: .addExternal(account: you.userID))
    }

    /// Redeems the code the page came back with (§4.12.2), once its `state` is this request's.
    /// A sign-in goes on a connection not signed in, a new one where the begin's closed; an
    /// addition only where its account is still signed in, since elsewhere the code would sign in
    /// rather than add.
    public func finish(_ authorization: Authorization, returnedTo url: URL) async throws {
        let redemption = try authorization.request.redemption(from: url)
        switch authorization.purpose {
        case .signIn:
            try await signIn(.externalCode(redemption))
        case .addExternal(let account):
            guard status == .signedIn, you?.userID == account else {
                throw PasskeyError.failed("This sign-in was being added to @\(account), which isn’t signed in here now. Sign in as @\(account), and add it again.")
            }
            var params = redemption.params
            params["scheme"] = "external"
            try saveRotatedToken(from: try await request("auth", .object(params)))
            noteAdded("external")
        case .passkey(.login, _, let since):
            let stopped = if case .stopped = status { true } else { false }
            if connection == nil || stopped || status == .signedIn { try await connectAfresh() }
            guard let connection else { throw Failure.notConnected }
            try await finishPasskey(redemption.params, action: .login, addsTo: nil, on: connection)
            rememberPasskeyPage(since: since ?? environment.now())
        case .passkey(.register, let account, _):
            guard status == .signedIn, let connection, let account, you?.userID == account else {
                let who = account.map { "@" + $0 } ?? "the account it began on"
                throw PasskeyError.failed("That passkey is for \(who), which isn’t signed in here now. Sign in as \(who), and add it again.")
            }
            try await finishPasskey(redemption.params, action: .register, addsTo: isGuest ? nil : record.account, on: connection)
        }
    }
}
