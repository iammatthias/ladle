# Ladle

Ladle is a native iOS client for the Apron chat protocol v11. Swift 6, SwiftUI, Apple frameworks
only. Several servers and several accounts per server: each account is its own `ServerRecord`
with its own session, token and files, so no store is keyed by a server's URL.

## Spec and references

- Implement to the spec and its fixtures, not to the TypeScript reference client. The spec is
  `PROTOCOL.md` and `EXTENSIONS.md` at the commit `scripts/SPEC` pins (clones at
  `~/Developer/forks/apron-server-go/testdata/apron` and `~/.cache/apron-reference/shazow_apron.git`;
  read with `git show <pin>:PROTOCOL.md`). The TS client in `.apron-web/src/lib/protocol/` is only
  a worked example.
- Keep the forks clones read-only.
- To follow a newer spec or apron-web: review the upstream changes first, then move the pin
  (`scripts/SPEC`, `tools/design/UPSTREAM`) and rerun the generator.
- When fixtures are added upstream, `ReplayFixtureTests`' aggregate test pins the file, variant and
  run counts; bump them deliberately.

## Rules

- Logic belongs in `Packages/ApronKit`, which `swift test` runs on the Mac. `Ladle/` is views only.
- Wire JSON goes through `JSONValue`, never Foundation's JSON types (big IDs, exact keys).
- Compare `log_id`s with `LogID` and order IDs or emoji with `codePointLess`, never `String.<`.
  Live-typing edits compare by code point, never `String ==`, which equates canonically
  equivalent texts.
- Replay: a record replaces only on a numerically greater `log_id`, or a tombstone at an equal
  one; a room record without `log_id` always replaces; replacement is whole.
- Tokens live only in the Keychain through `TokenStore`; `ServerRecord` and `servers.json` never
  hold one.
- Apple frameworks only. A third-party package needs a justified entry here; there are none (the
  terminal is Ladle's own `TerminalScreen`, not SwiftTerm).
- Any new framework or API: check whether it is a required-reason API and keep
  `Ladle/PrivacyInfo.xcprivacy` and `docs/PRIVACY.md` (the policy TestFlight links to) true.
  Today they declare no tracking and no collected data, and `UserDefaults` with reason `CA92.1`.
- Bundle no fonts beyond the ones apron-web carries for its themes (Recursive, Nunito, OFL 1.1).
  Other faces come only from the device, as on the web.

## Generated files

Edit the generator, never the output:

- `Ladle.xcodeproj` from `project.yml` (XcodeGen, gitignored).
- `Config/Ladle.entitlements` from `scripts/associated-domains.sh` (gitignored).
- `WebTokens.swift` and `Ladle/Design/Tokens.swift` from `tools/design/tokens.py`; theme goldens
  from `theme-goldens.py`; `Ladle/Fonts` from `fonts.py`. All read apron-web at the pin.
- Fixture copies under `Packages/ApronKit/Tests/ApronKitTests/Fixtures` from
  `scripts/sync-fixtures.sh`.

## Design

- Ladle follows apron-web (`~/Developer/forks/apron-web`, `origin/main`), translated through the
  HIG. Its narrow layout (under 720 px) is the iPhone reference; its wide layout (960 px and up)
  is the iPad split view.
- Tokens are generated, never copied by hand. Every token reads the active theme, so a new theme
  redraws every view with no per-view code.
- Accent is what you can do; denim is where you can go. Every status color carries a word or a
  shape, and the private color always comes with its lock.
- Anything tappable gets 44 pt (`touchTarget()`). Use native controls where the HIG expects them,
  styled with the tokens.
- Use inline navigation titles everywhere: large titles do not draw on Catalyst, and inline matches
  the web's 48 px header.

## Parity with apron-web

Ladle has every apron-web feature in an iOS form and never leaves one out. `docs/PARITY.md` tracks
each one. Update its row in the same commit as the work, and add rows when an apron-web merge
brings a new feature.

## Design review

Review screens with `./build.sh shots <out>`: `LadleShots` is a debug-only Mac Catalyst target
that renders every screen from `PreviewFixtures`. Never restart CoreSimulator's services or kill
its processes.

The simulator runs. Standard iPhones need the iOS 27.3 runtime ("Ladle iPhone" is an iPhone 17 on
it); the installed iOS 27.1 and 27.2 runtimes run only the iPhone Duo.
`DEST='platform=iOS Simulator,id=<udid>' ./build.sh smoke <dir>` runs `LadleLiveSmoke` against the
public demo. Run it on "Ladle iPhone" and an iPhone Duo before a release.

- Renderer-only knobs (`fixedTypeSize`, `shotPins`, `heldPaneLoading`, `scenePhase = .inactive`,
  `canScan`, `startMethod`, `startPasskeyOffer`) are never set by the app.
- Do not register this Mac with the developer account (`-allowProvisioningUpdates`) to run the app
  as "Designed for iPad" unless the owner asks.
- `docs/DESIGN-REVIEW.md` has what a Mac render cannot show and why other routes failed.

## Identity and sign-in

The research behind these rules, with Apple doc links and what still needs a device, is in
`docs/IDENTITY-NOTES.md`.

- A sign-in link never signs in by itself: it fills in the server and token, and the user taps
  Connect (link.apron.chat SPEC §6).
- A token is bound to the origin of the client that obtained it, so each `ServerRecord` has its own
  `origin` sent as the `Origin` header. Device tokens from `/invite-device add` sign in from any
  origin.
- External sign-in is §4.12's OAuth 2.1 profile: `client_id` `app.ladle.ios`, redirect
  `app.ladle.ios:/signed-in`, through `ASWebAuthenticationSession`.
- Passkeys work only for the build's associated domains, and the record's origin must be
  `https://<rpID>`, since the platform signs that. Check before the system sheet opens. Where the
  RP ID isn't an associated domain, the begin's passkey page (§4.10.1) opens instead.
- The associated domains are the owner's private server names. They live in the gitignored
  `Config/Domains.xcconfig`. Never commit it, a token, or the owner's personal identifiers. The
  team ID and bundle ID are fine.
- Ladle shows no notifications and registers no push, by the owner's choice; don't add the Push
  Notifications capability.

## Build

- The deployment target is iOS 27.1. Xcode ships the iOS 27.3 SDK; the target stays 27.1 by the
  owner's choice. `Package.swift`'s iOS 27.0 is a floor for
  `LadleShots`, not the app's target.
- `./build.sh test` needs the "Ladle iPhone" simulator. The package gate below needs none.
- Integration tests skip when `aprond` is missing (default
  `../apron-server-rust/target/release/aprond`, or `APROND`). Set `APRON_REQUIRE_SERVER=1`
  before you count them as run.
- `TimelineBenchmark` runs only with `LADLE_BENCH=1`, in a release build, alone. Read medians
  against the spread and the machine's load.
- `tools/testflight.sh` and `tools/beta.sh` upload to App Store Connect. The build number is the
  commit count, so they need a clean tree.
- Delete simulators you create once a phase is done, except "Ladle iPhone". Delete `build/` when a
  session ends.
- Keep `main` current on origin.

## Verify

```sh
scripts/sync-fixtures.sh --check && swift test --package-path Packages/ApronKit
scripts/check-frames.sh
./build.sh build
./build.sh shots /path/to/out
```

`scripts/check-frames.sh` checks the frames Ladle sends against the pinned schema. Before a release,
also run `APRON_INTEROP_URL=ws://… swift test --package-path Packages/ApronKit --filter InteropTests`
against another Apron 11 server, such as apron-server-go.
