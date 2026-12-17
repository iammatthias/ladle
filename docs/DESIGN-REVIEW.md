# Design review: limits of the Mac render

Moved from AGENTS.md. Why screens are rendered with `LadleShots` on Mac Catalyst, and what a still cannot show.

The simulator also runs here now, for a live check rather than a review of every screen.
Standard iPhones need the iOS 27.3 runtime, and "Ladle iPhone" is an iPhone 17 on it. The
installed iOS 27.1 and 27.2 runtimes run only the iPhone Duo. `./build.sh smoke <dir>`, with
`DEST='platform=iOS Simulator,id=<udid>'`, installs the app fresh and runs `LadleLiveSmoke`
against the public demo. Run it on "Ladle iPhone" and on an iPhone Duo before a release. On the
Duo's outer display the system moves the navigation buttons into a status column on the right,
and the content lays out beside it. Use `simctl io screenshot --display=1` (outer) or `3`
(inner), since the Duo has two displays.

Limits of the Mac render, each checked on this machine:

- `UIView.drawHierarchy` does not see a sheet's window or a confirmation dialog, so sheets render
  as root views, and the sign-in link dialog's words are covered by `SignInLinksTests` instead.
- A video has no frame to draw, so its tile stays black.
- `TZ=UTC` keeps the times reproducible.
- Mac Catalyst ignores Dynamic Type: `UIFontMetrics` returns 17 pt for body at AX XXL. The
  renderer sets the `fixedTypeSize` environment value, which sizes text roles from the HIG's
  iOS Dynamic Type table. The app never sets it. System chrome (navigation bar buttons, list
  chevrons) stays at its default size in the AX3 shot.
- Large navigation titles do not draw on Catalyst, so every screen uses inline titles, which
  also match the web's 48 px header.
- The software keyboard never appears on a Mac, so the reaction picker shows its field without
  the emoji keyboard.
- Gestures (swipe actions) and haptics cannot be shown in a still.
- The renderer sets `scenePhase` to `.inactive`: every room shot reads one store, and a pane in
  the active app marks its room read, which would strip the New line and the badges from the
  shots after the first. The app never sets it.
- A still has no scrolling and the capture comes after the floating day's 1.2 s and the pulse's
  0.9 s, so the renderer sets `shotPins` (`Timeline/TimelinePolish.swift`): the floating day
  held shown, the pulse frozen a third of the way, and a row scrolled to. The app never sets it.
- VisionKit's scanner does not exist on Mac Catalyst, so the camera cover is never shot; the
  renderer passes `canScan: true` to show the Scan QR Code entry, and seeds the scanned state
  through `prefill`, the path a tapped link takes.

Why not the other routes: running the iOS app as "Designed for iPad" on this Mac fails twice.
First, `xcodebuild -destination 'platform=macOS,variant=Designed for iPad,arch=arm64'` says "My
Mac's iOS Support Version 27.0 is less than Ladle.app's iOS 27.1 deployment target". With the
target lowered to 27.0, it says "Provisioning profile "iOS Team Provisioning Profile: *"
doesn't include the currently selected device" (this Mac). Fixing that means registering this
Mac with the developer account (`-allowProvisioningUpdates`), which an agent should not do
unasked. An ad-hoc signed iOS build launched with `open` fails with "incorrect executable
format". The third route, `ImageRenderer` in a macOS test host, was not tried once Catalyst
worked.
