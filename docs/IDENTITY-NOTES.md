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

- External sign-in (§4.12) is the spec's OAuth 2.1 profile (`Kit/Authorization.swift`,
  `Kit/ServerSession+Authorization.swift`, `Servers/WebAuthorization.swift`). The begin
  (`scheme: external`, with `ext.auth_external.prefer` for the way picked) returns `external.url`.
  Ladle adds `response_type=code`, `client_id=app.ladle.ios`, `redirect_uri=app.ladle.ios:/signed-in`,
  a PKCE `S256` challenge, a fresh `state`, and `resource`, the server's origin worked out from the
  record's address (§4.12.1), to the page's own query, which it keeps byte for byte (recipe
  `native_passkeys.md` step 5). The page opens in `ASWebAuthenticationSession` through SwiftUI's
  `webAuthenticationSession`, with the callback `.customScheme("app.ladle.ios")`. The redirect is
  a scheme with a `.`, since §4.12.3 lets a server refuse any other (the old `ladle-signin` had
  none); a custom-scheme callback needs no Info.plist URL type, as the session catches it itself.
  The answer is checked in order: `state` must be this request's, `error=access_denied` is a quiet
  cancel and any other `error` a failure, and an `iss` that is present must equal `external.issuer`,
  else the server's origin (RFC 9207). An answer without `iss` is taken: `state` already ties it to
  this request, and apron-web skips the check. The code is redeemed with `code`, `code_verifier`,
  `redirect_uri` and `client_id`. A sign-in redeems on a connection not signed in, a new one where
  the begin's closed; an addition only where its account is still signed in, since elsewhere the
  code would sign in rather than add. The verifier and `state` stay in memory. A page `url` other
  than `https`, or `http` on a loopback host, is refused before anything opens. A token from a code
  signs in from any origin (§4.12.4), so `ServerRecord.origin` does not matter for it. Apple's
  documentation for the session
  (https://developer.apple.com/documentation/authenticationservices/aswebauthenticationsession)
  says nothing about passkeys or WebAuthn inside it; an Apple engineer's forum reply
  (https://developer.apple.com/forums/thread/738229) points third-party sign-in at the session,
  which is suggestive, not documentation. No reference server offers `external` (aprond answers
  `unsupported`), so the flow is tested against a scripted server only. Not tried on a device:
  the session's prompt and its return to `app.ladle.ios:`.
- Proposals (`Proposals.swift`, as apron-web's `proposals.ts`): every email proposal, sign-in or
  addition, is remembered by its `state` in `proposals.json` beside `servers.json`, 8 at most,
  for an hour, before it is sent. A sign-in link with that `state` continues it only when its
  `server` is the address the proposal went to (§4.11.2, `LinkRoute.proposal`), and is dropped
  otherwise (`LinkRoute.dropped`). The Connect sheet runs a pasted or scanned link through the
  same rule (`SessionStore.linkUse`), keeping the link the Token field's token came from, and
  sends its token only to the server the link names. Any other sign-in link for a saved server opens
  `SignInLinkPrompt`'s dialog (`App/SignInLinkDialog.swift`: Sign In, and Add It where an account
  is signed in there), and presents its token as `token`.
- A token goes only to the address it came from (§3.2.1): a saved record given another address
  is another server, added as a new record under a new id beside the old one, which keeps its
  token, queued actions, kept history and drafts, as apron-web keeps what it kept for each
  address (`SessionStore.save`, `ConnectForm.saved(at:)`). Nothing changes until `servers.json`
  holds the change (`AddressChangeTests`).
- Build 278 kept a record's id, and its token, when its address was edited, and presented the
  token at the new address. Nothing it saved says which records were edited, so a record without
  `ServerRecord.credential` loses its token at load and its sign-in screen says "The update signed
  you out of this account." A session presents a saved token only for a record settled as
  `fromURL`, so a token the Keychain won't delete is never sent either. What else a session sends
  on its own once signed in goes for every 278 record, token or not, since one signed out or
  refused a resume may have moved too: read positions (sent as cursors) and kept history (whose
  rooms catch up). Drafts and room order stay, since nothing sends them unasked. A record whose
  deletion fails, or whose files the device won't read (only a missing file counts as deleted),
  stays `unproven`: its session presents no token, refuses any sign-in before a credential goes,
  and the next load tries again
  (`UpdateSignOutTests`).
- "Never signed in" is a saved fact, `ServerRecord.hasSignedIn`, never read off a missing account
  and token: a record signed out keeping its history has neither, and still keeps its place when
  its address changes. Records saved before the field are taken to have signed in.
- Additions (§4.11.1, §4.11.3, §4.12.4, `ServerSession+SignInWays.swift`,
  `ServerSession+Authorization.swift`): Add Email proposes on the signed-in connection, which
  alone takes the code; an Add row for each of the server's external ways begins there and
  redeems there; Add Passkey registers on it. `ServerRecord.Account.added` keeps what was added on
  this device, and `wayBack` is apron-web's nudge (§3.2.1's SHOULD): the profile bar's "Add a
  sign-in" and the Sign-in section's line.
- Native passkeys with `ASAuthorizationPlatformPublicKeyCredentialProvider` for the owner's own
  domains (`Passkeys.swift`, `ServerSession.usePasskey`, `Servers/PlatformPasskeys.swift`). Both
  steps go on one connection; `register` on a signed-out connection joins as a guest first, since
  aprond refuses it otherwise ("Sign in as a guest before adding a passkey") and makes a guest's
  registration a new account under a new `user_id`. Before the system sheet opens:
  apron-web's RP ID check (#183, `PasskeyChallenge`: the RP ID is `rp.id` when registering and
  `rpId` when signing in, and options without one are refused (§4.10); it must be the host, or a
  domain of two labels or more that the host is under), then the build's associated domains must cover the RP ID as Apple matches them: Apple's
  docs say a `*.` prefix matches "all of its subdomains" for every service but App Clips, and that
  `example.com`, `www.example.com` and `support.example.com` each need an entry, so `*.example.com`
  covers `a.example.com` and `a.b.example.com`, a parent included, but not `example.com`. The owner
  chose this so a wildcard entry makes passkeys work on any server under it. It stands in for
  §4.10's public suffix refusal: Apple has no public suffix API, a hand-kept list missed most of
  the real one (`s3.amazonaws.com`), and the platform runs a ceremony only for a domain whose
  association file names Ladle, which a public suffix's operator never serves. No entitlement
  reaches arbitrary third-party domains: `com.apple.developer.web-browser.public-key-credential`
  is only for an app that acts as the user's web browser, so a server outside the associated
  domains signs in through its passkey page (§4.10.1). The build's associated domains are read as
  `PasskeyDomains`, from the Info.plist key `LadlePasskeyDomains`, since entitlements can't be
  read at run time. Last, the record's origin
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
    can't use passkeys natively: the begin's `external` page, where it sends one, opens instead
    (below); without one the Passkey method offers the web client in Safari, where the user
    signs in and gets a token for this device (`/invite-device add`). The demo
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
  - The passkey page (§4.10.1, `PasskeyPage.swift`, as apron-web's `PasskeyPageNeeded`,
    `PasskeyPageOffered` and `passkey-route-memory.ts`): a begin may carry `external` beside or
    in place of its options. Where Ladle can't run the ceremony (the RP ID isn't an associated
    domain, the origin doesn't match, no options), the page opens at once in the same
    `ASWebAuthenticationSession` as external sign-in; where the sheet was dismissed or failed, or
    the server refused the passkey, it is only offered ("Didn’t find your passkey?" with **Try on *host***), since the user may have said no on purpose. The request adds the §4.12 parameters
    plus `login_hint` (the account's `user_id`, for a login) and `rp_id_last` (the RP ID the
    device was asked for and came back without, so the page tries it last). The code finishes
    `webauthn` with `code`, `code_verifier`, `redirect_uri` and `client_id`: a login on a
    connection not signed in, a new one where the begin's closed; a registration only where its
    account is still signed in. A page login keeps `ServerRecord.passkeyPageSince`, and the next
    login opens the page first for 30 days from the first time; taking it uses it up, a native
    sign-in forgets it, and a new address starts without it. aprond has no passkey page, so this is
    covered against a scripted server only (`SignInWaysTests`).
  - Needs a device: that the sheet appears and the platform's `clientDataJSON` origin is
    `https://<rpID>` (the forum reply above); that the association is picked up from the
    owner's server (Apple's CDN caches the file); and the cross-device (QR) passkey path.
