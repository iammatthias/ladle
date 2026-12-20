import Foundation

/// An email addition proposed on the signed-in connection (§4.11.1): only that connection
/// approves it with a code.
public struct PendingAddition: Hashable, Sendable {
    /// The address the code went to.
    public var email: String
    var state: String
    var connection: Int
}

/// Passkeys (§4.10), email additions to an account (§4.11.1, §4.11.3) and sign-in links
/// (§4.11.2), as apron-web's `usePasskey`, `requestEmailCodeToAdd`, `addWithCode`,
/// `addWithLink` and `signInWithLink`.
extension ServerSession {
    // MARK: Passkeys

    /// Whether the server offers passkeys for signing in (`auth`) or creating accounts (`signup`).
    public var offersPasskeys: (signIn: Bool, signUp: Bool) {
        guard let server else { return (false, false) }
        return (server.auth.contains("webauthn"), (server.signup ?? server.auth).contains("webauthn"))
    }

    /// A passkey account whose saved token the server refused, on a server that still takes
    /// passkeys: one tap signs back in (apron-web's "Sign in with your passkey to continue.").
    /// Every sign-in clears `heldAccount`; `you` stays set through a refused resume.
    public var passkeyHold: Bool {
        guard let held = heldAccount, held.methods.contains("webauthn") else { return false }
        return offersPasskeys.signIn
    }

    /// Runs one passkey ceremony, started by the user's tap. `login` signs in on a connection
    /// with no identity (a signed-in one is replaced first). `register` needs a signed-in
    /// connection, as servers make a guest's registration a new account under a new `user_id`
    /// (with `name`, which also labels the passkey) and add one to an account; signed out, it
    /// joins as a guest first. Both steps go on one connection, and a drop between them fails.
    ///
    /// Where the begin also names the server's passkey page (§4.10.1), a ceremony that can't run
    /// here throws `PasskeyPageRoute.needed`, as does a login where the page worked within 30
    /// days; one that ends here without a passkey the server took throws `.offered`.
    @discardableResult
    public func usePasskey(_ action: PasskeyAction, name: String? = nil, with authenticator: any PasskeyAuthenticator) async throws -> UserObject {
        guard record.credential != .unproven else { throw UpdateUnfinished() }
        let offered = offersPasskeys
        guard action == .login ? offered.signIn : offered.signUp || offered.signIn else { throw PasskeyError.notOffered }
        let stopped = if case .stopped = status { true } else { false }
        if connection == nil || stopped || (action == .login && status == .signedIn) {
            try await connectAfresh()
        }
        if action == .register, status == .signedOut, let connection {
            _ = try await authenticate(.guest(name: nil), on: connection)
        }
        guard let connection else { throw Failure.notConnected }
        let number = connectionNumber
        let account = status == .signedIn && !isGuest ? record.account : nil
        // Taking the page's memory uses it up: only a page sign-in that comes back keeps it again.
        let since = action == .login ? passkeyPageRemembered : nil
        if since != nil { rememberPasskeyPage(since: nil) }
        let requested = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var begin: [String: JSONValue] = ["scheme": "webauthn", "action": .string(action.rawValue), "step": "begin",
                                          "agent": .string(environment.agent)]
        if action == .register, !requested.isEmpty { begin["name"] = .string(requested) }
        let options = try await connection.request("auth", params: .object(begin))
        let page = External(options["external"])
        let purpose = Authorization.Purpose.passkey(action, account: action == .register ? you?.userID : nil, since: since)
        func onPage(rpIDLast: String? = nil) throws -> Authorization? {
            guard let page else { return nil }
            let hints = AuthorizationHints(loginHint: action == .login ? (record.account ?? heldAccount)?.userID : nil, rpIDLast: rpIDLast)
            return try authorization(page, for: purpose, hints: hints)
        }
        if since != nil, let authorization = try onPage() { throw PasskeyPageRoute.needed(authorization) }
        let challenge: PasskeyChallenge
        do {
            guard options["challenge_id"] != nil || options["public_key"] != nil || page != nil else { throw PasskeyError.onlyFirstParty }
            challenge = try PasskeyChallenge(result: options, action: action, server: record.url)
            try challenge.check(domains: environment.passkeyDomains, origin: record.origin)
        } catch let error as PasskeyError {
            // This app can't use the RP ID (§4.10.1): the server's page can, where it has one.
            guard let authorization = try onPage() else { throw error }
            throw PasskeyPageRoute.needed(authorization)
        }
        let label = requested.isEmpty ? you.flatMap { $0.json["name"]?.stringValue } : requested
        let credential: PasskeyCredential
        do {
            credential = try await authenticator.credential(for: challenge, name: challenge.passkeyName(labelled: label))
        } catch let error as PasskeyError {
            // A dismissed sheet asked the device for this RP ID and got nothing: the page is told
            // to try it last (`rp_id_last`). A platform failure didn't ask it.
            let asked = action == .login && error == .cancelled
            guard let authorization = try onPage(rpIDLast: asked ? challenge.rpID : nil) else { throw error }
            throw PasskeyPageRoute.offered(authorization, refusal: nil)
        }
        guard connection === self.connection, connectionNumber == number else { throw PasskeyError.connectionChanged }
        do {
            let identity = try await finishPasskey(["challenge_id": .string(challenge.challengeID), "credential": credential.json],
                                                   action: action, addsTo: account, on: connection)
            // A sign-in worked here: the next one asks the device first, as this one did.
            if action == .login { rememberPasskeyPage(since: nil) }
            return identity
        } catch let error as RPCError where action == .login && error.code == RPCError.Code.denied && error.retryAfter == nil {
            // The server refused the passkey the device gave: the page may take another.
            guard let authorization = try onPage(rpIDLast: challenge.rpID) else { throw error }
            throw PasskeyPageRoute.offered(authorization, refusal: error.message)
        }
    }

    /// A finish step (§4.10) with a credential or a passkey page's code, and what follows it:
    /// signing in, or a guest becoming an account, is followed by what follows a sign-in
    /// (§4.5.4); a passkey added to `account` changes no one.
    @discardableResult
    func finishPasskey(_ proof: [String: JSONValue], action: PasskeyAction, addsTo account: ServerRecord.Account?, on connection: Connection) async throws -> UserObject {
        var finish = proof
        finish["scheme"] = "webauthn"
        finish["action"] = .string(action.rawValue)
        finish["step"] = "finish"
        finish["agent"] = .string(environment.agent)
        let signsIn = account == nil
        if signsIn { resetMutes() }
        let auth = try await connection.send("auth", params: .object(finish))
        let rooms = signsIn ? try await connection.send("room_list", params: ["filter": "joined", "members": true]) : nil
        let result = try await auth.value
        guard let identity = UserObject(result["you"]) else { throw Failure.notSignedIn }
        if account != nil, action == .register {
            try saveRotatedToken(from: result)
            noteAdded("webauthn")
        } else {
            try await adoptSignIn(identity, result: result, method: "webauthn", presented: nil, registered: true, rooms: rooms,
                                  on: connection, keepsState: action == .register)
        }
        return identity
    }

    // MARK: Additions

    /// Proposes adding an email address to the signed-in account (§4.11.1), on this connection,
    /// which the server mails a code for.
    public func proposeEmailAddition(_ email: String) async throws {
        guard status == .signedIn, let you else { throw Failure.notSignedIn }
        guard server?.auth.contains("email") == true else {
            throw PasskeyError.failed("This server does not sign in with email, so an address can’t be added")
        }
        let state = environment.makeState()
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        proposals.remember(Proposal(kind: .addition, server: record.id, state: state, email: address, account: you.userID,
                                    expires: environment.now().addingTimeInterval(Proposals.lifetime)),
                           now: environment.now())
        do {
            _ = try await request("auth", ["scheme": "email", "email": .string(address), "state": .string(state), "agent": .string(environment.agent)])
        } catch {
            proposals.forget(state)
            throw error
        }
        pendingAddition = PendingAddition(email: address, state: state, connection: connectionNumber)
    }

    /// Approves the open addition with its code, on the connection that proposed it (§4.11.3). A
    /// wrong code leaves it open to try again.
    public func approveAddition(code: String) async throws {
        // apron-web sends whatever is typed; a link's token goes only through the link's checks.
        if SignInText(code)?.isLink == true { throw PasskeyError.failed("That’s a link, not a code. Open the link from the email, or type its code here.") }
        guard let pending = pendingAddition, pending.connection == connectionNumber else { throw Failure.noAddition }
        let result = try await request("auth", ["scheme": "email", "token": .string(code.trimmingCharacters(in: .whitespacesAndNewlines))])
        try saveRotatedToken(from: result)
        proposals.forget(pending.state)
        pendingAddition = nil
        noteAdded("email")
    }

    /// Approves an email addition with a link's token: one with the `state` of this device's
    /// addition, or one the user chose to add from the link dialog (§4.11.3).
    public func approveAddition(link token: String, proposal: Proposal?) async throws {
        // A link that opened the app comes before its session has signed back in (apron-web's
        // `sessionSettled`); an addition approves only on the account that proposed it (§4.11.3).
        for _ in 0 ..< 200 where status != .signedIn {
            if case .stopped = status { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard status == .signedIn, let you else { throw Failure.notSignedIn }
        if let account = proposal?.account, you.userID != account {
            throw PasskeyError.failed("This link adds a sign-in to another account than the one signed in here. Sign in to that account, then open it again.")
        }
        guard server?.auth.contains("email") == true else {
            throw PasskeyError.failed("This server does not sign in with email, so no address can be added")
        }
        let result = try await request("auth", ["scheme": "email", "token": .string(token)])
        try saveRotatedToken(from: result)
        if let proposal { proposals.forget(proposal.state) }
        if let proposal, pendingAddition?.state == proposal.state { pendingAddition = nil }
        noteAdded("email")
    }

    // MARK: Links

    /// Signs in with a link's token (§4.11.2): with this device's proposal, as `email`;
    /// otherwise, once the user confirmed it, as `token`, remembered as a `link` where the server
    /// signs in with email, else as a token, such as an invite's (apron-web's `linkMethod`).
    @discardableResult
    public func signIn(link token: String, proposal: Proposal?) async throws -> SignInOutcome {
        let linked = server?.auth.contains("email") == true
        let outcome = try await signIn(proposal != nil ? .ownLink(token) : linked ? .link(token) : .token(token))
        if let proposal { proposals.forget(proposal.state) }
        return outcome
    }

    /// The account to add a link's sign-in to, for the link dialog: the one signed in here,
    /// guests included.
    public var linkAddAs: String? {
        guard status == .signedIn, let you else { return nil }
        return users.displayName(for: you)
    }

    /// The "add a sign-in" nudge (§3.2.1): for an account with a token to resume, not a guest.
    public var wayBack: [AddableScheme]? {
        guard resumable, !isGuest, let account = record.account, let server else { return nil }
        return WayBack.suggested(auth: server.auth, methods: account.methods)
    }
}
