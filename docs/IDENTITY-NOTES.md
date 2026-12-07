# Identity and sign-in: research notes

Moved from AGENTS.md. The rules drawn from these notes are in AGENTS.md, "Identity and sign-in".

The primary v1 sign-in is a bearer token (`scheme: "token"`, §3.2.1), pasted into the app or
scanned from a QR code, obtained from another client. This works today with no server changes:
the web client has a "sign in with a token the server gave you" mode, the public demo issues
tokens through `/invite-bot` (a bot identity), and the protocol allows a command that issues
more tokens. The Rust server's `/invite-device add [<id>]` (after apron-server-cloudflare's) mints a
device token for the signed-in account that signs in from any origin, or with none; its `auth`
result carries no `token`, so the device keeps the one it presented. Its notice includes a §A.4
sign-in link (`https://link.apron.chat/#server=…&token=…`), which apron-web and Ladle show as a QR code.
The server writes the link only with `--public-url`.
Adding a server, a scan of that link fills in the server and the token, and you tap Connect; a
link never signs in by itself (link.apron.chat SPEC §6). `ConnectView.canScan` hides the scan
entry where `DataScannerViewController` is unavailable; only the renderer sets it.

Other tokens are bound to the origin of the client that obtained them (§3.2.1, §4.10). So each
`ServerRecord` stores an `origin` (for example `https://web.apron.chat`), defaulted to
`https://<host>` of the server URL and editable by the user, and `WebSocketTransport` sends it as
the `Origin` header on the upgrade request. Apple's reserved-header list for URLSession is
Content-Length, Authorization, Connection, Host, Proxy-Authenticate, Proxy-Authorization, and
WWW-Authenticate; `Origin` is not on it
(https://developer.apple.com/documentation/foundation/nsurlrequest, "Reserved HTTP headers").
Apple does not state that a request-set `Origin` reaches the WebSocket handshake. Phase 2
confirmed it on macOS: aprond admits an upgrade with no `Origin`, and refused
`URLSessionWebSocketTask`'s upgrade with 403 when the record's origin was
`https://evil.example` (`testTheServerSeesTheOriginHeader`). Not yet confirmed on a device.

Also email with a typed code (§4.11), passkeys and the server's own sign-in page:

- External sign-in (§4.11.5) opens the server's page in `ASWebAuthenticationSession`, through
  SwiftUI's `webAuthenticationSession` (`Servers/ExternalSignIn.swift`). The proposal's
  `return_url` is the record's origin (`SignInPage.returnURL`), and only where that host is one of
  the build's associated domains, since the session's `.https(host:path:)` callback requires "a
  member of a domain associated with the app" (the symbol's documentation, iOS 17.4); it does not
  say which service, and only `webcredentials` entries are added. link.apron.chat cannot be the
  return: its association file lists another team's app under `applinks` only (fetched
  2026-10-31). Elsewhere the proposal has no `return_url`, the page shows a code, the session
  stays open (a callback scheme that never fires) until the user closes it, and the code goes in
  the form on the proposing connection. A page `url` other than `https`, or `http` on a loopback
  host, is refused before anything opens. Apple's documentation for the session
  (https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession)
  says nothing about passkeys or WebAuthn inside it; an Apple engineer's forum reply
  (https://developer.apple.com/forums/thread/738229) points third-party sign-in at the session,
  which is suggestive, not documentation. No reference server offers `external` (aprond answers
  `unsupported`), so the flow is unit-tested against a scripted server only.
- Proposals (`Proposals.swift`, as apron-web's `proposals.ts`): every email and external proposal,
  sign-in or addition, is remembered by its `state` in `proposals.json` beside `servers.json`,
  8 at most, for an hour, before it is sent. A sign-in link with that `state` continues it on the
  proposal's server whatever `server` it names (`LinkRoute.proposal`); any other sign-in link for
  a saved server opens `SignInLinkPrompt`'s dialog (`App/SignInLinkDialog.swift`: Sign In, and
  Add It where an account is signed in there), and presents its token as `token`.
- Additions (§4.11.1, §4.11.3, `ServerSession+SignInWays.swift`): Add Email and Add External
  Sign-In propose on the signed-in connection, which alone takes the code; Add Passkey registers
  on it. `ServerRecord.Account.added` keeps what was added on this device, and `wayBack` is
  apron-web's nudge (§3.2.1's SHOULD): the profile bar's "Add a sign-in" and the Sign-in section's
  line.
- Native passkeys with `ASAuthorizationPlatformPublicKeyCredentialProvider` for the owner's own
  domains (`Passkeys.swift`, `ServerSession.usePasskey`, `Servers/PlatformPasskeys.swift`). Both
  steps go on one connection; `register` on a signed-out connection joins as a guest first, since
  aprond refuses it otherwise ("Sign in as a guest before adding a passkey") and makes a guest's
  registration a new account under a new `user_id`. Before the system sheet opens:
  apron-web's RP ID check (#183, `PasskeyChallenge`: the RP ID is `rp.id` when registering and
  `rpId` when signing in, else the server's host; it must be the host or a domain the host is
  under), then the build's associated domains (`PasskeyDomains`, from the Info.plist key
  `LadlePasskeyDomains`, since entitlements can't be read at run time), then the record's origin
  must be `https://<rpID>`: aprond binds the ceremony and its token to the connection's `Origin`
  (`with_registration_origin(c.origin)`), and the platform signs `https://<rpID>`. A held session
  (`heldAccount`, `passkeyHold`): a passkey account whose saved token the server refused signs
  back in with one tap on the room list's banner. Constraints, from Apple's docs unless marked:
  - The app needs a `webcredentials:<domain>` associated domain, and the server must serve
    `https://<domain>/.well-known/apple-app-site-association` over https with a valid certificate
    and no redirects, listing `MP92RCAPRG.app.ladle.ios` under `webcredentials.apps`
    (https://developer.apple.com/documentation/xcode/supporting-associated-domains). "You need to
    have an associated domain with the webcredentials service type when making a registration
    or assertion request; otherwise, the request returns an error"
    (https://developer.apple.com/documentation/authenticationservices/supporting-passkeys).
  - The platform puts `https://<rpID>` in `clientDataJSON` as the origin, where rpID is the
    `relyingPartyIdentifier` passed to the API, so the server's `--webauthn.origin` must include
    it. Source: an Apple Systems Engineer's reply, not a documentation page
    (https://developer.apple.com/forums/thread/719003). The association file supports no custom
    ports (https://developer.apple.com/forums/thread/735218, Apple engineer), so the origin
    carries none.
  - `localhost` cannot be an associated domain. Not found stated in Apple's docs; it follows
    from the file having to be served over https from a fully qualified domain.
  - The domains are the owner's private server names, so they live in the gitignored
    `Config/Domains.xcconfig` (`APRON_ASSOCIATED_DOMAINS`, space- or comma-separated), with
    `Domains.example.xcconfig` committed. `Config/Ladle.entitlements` is generated and
    gitignored: xcodegen writes `applinks:link.apron.chat`, then `scripts/associated-domains.sh`
    (run by `build.sh` and `tools/testflight.sh` after `xcodegen generate`) adds
    `webcredentials:<domain>` for each entry. An empty list adds nothing, rather than a bare
    `webcredentials:`, and an entry that is not a domain stops the build, since the app's
    `LadlePasskeyDomains` would still list it. `ServerRecord.rpID` stays optional and unused.
  - A server whose domain is not among them (`server.apron.chat`, whose RP ID is `apron.chat`)
    can't use passkeys here: the Passkey method says so and offers the web client in Safari,
    where the user signs in and gets a token for this device (`/invite-device add`). The demo
    offers `webauthn` only to its web client's origin, and no `external` or `email` (its `server`
    frame from origin `https://server.apron.chat` lists `token` and `guest`, fetched 2026-10-31).
  - Verified here: the ceremony's server side and Ladle's WebAuthn JSON, against aprond
    (`PasskeyIntegrationTests`, with `SoftwareAuthenticator`, a CryptoKit P-256 authenticator
    that writes `none` attestation and `clientDataJSON` with origin `https://<rpID>`, as iOS
    does): a guest creates an account, another connection signs in with the passkey and its
    token resumes, a passkey is added to an email account and signs in to it, and a mismatched
    origin is refused before any sheet. The owner's server serves the association file with
    `webcredentials.apps` `["MP92RCAPRG.app.ladle.ios"]`, and its deploy passes
    `--webauthn.rp-id` and `--webauthn.origin https://<host>` for its own host, which is what
    the platform signs (checked 2026-10-31). `scripts/associated-domains.sh` writes the
    entitlements and the Info.plist key expands.
  - Needs a device: that the sheet appears and the platform's `clientDataJSON` origin is
    `https://<rpID>` (the forum reply above); that the association is picked up from the
    owner's server (Apple's CDN caches the file); `ASWebAuthenticationSession`'s `.https`
    callback with a `webcredentials` domain; and the cross-device (QR) passkey path.
- Push while closed is built and off: `LADLE_PUSH` in `Config/Domains.xcconfig` (`development` or
  `production`) adds `aps-environment` through `scripts/associated-domains.sh` and the Info.plist
  key `LadlePushEnvironment`. Leave it empty until the App ID has Push Notifications and a relay
  runs (docs/PUSH.md); with it set and no capability, automatic signing fails.
