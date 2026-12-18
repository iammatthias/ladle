#!/bin/zsh
# build.sh [build|test|shots <dir>|smoke <dir>]
# Builds or tests the Ladle scheme with DerivedData in ./build. Tests need a simulator: the
# "Ladle iPhone" device if it exists, else set DEST. A build with no simulator runtime falls
# back to the generic iOS Simulator destination.
# `test` also checks that the tokens, theme goldens, fonts and standard emoji match apron-web's pins.
# `shots <dir>` builds the LadleShots Mac Catalyst renderer and writes the web-parity PNGs
# and contrast.json to <dir>; it needs no simulator. LADLE_SHOTS_ONLY=<text> takes only the
# shots whose file name contains it. Each checkout's renderer gets its own bundle id: two
# copies under one id, from two worktrees, both stall until the timeout and write nothing.
# `smoke <dir>` runs LadleLiveSmoke's UI test against the public demo server on the simulator DEST
# names (`platform=iOS Simulator,id=<udid>`), from a fresh install, and writes its screenshots to <dir>.
set -o pipefail
cd "$(dirname "$0")"
ACTION=${1:-build}
SCHEME=${SCHEME:-Ladle}

if [[ $ACTION == shots ]]; then
  OUT=${2:?usage: build.sh shots <dir>}
  [[ -f Config/Domains.xcconfig ]] || cp Config/Domains.example.xcconfig Config/Domains.xcconfig
  xcodegen generate -q
  xcodebuild -project Ladle.xcodeproj -scheme LadleShots \
    -destination 'platform=macOS,variant=Mac Catalyst,arch=arm64' \
    -derivedDataPath "${DERIVED_DATA:-build}" \
    PRODUCT_BUNDLE_IDENTIFIER="app.ladle.ios.shots.$(print -rn -- $PWD | shasum | cut -c1-8)" \
    build 2>&1 | grep -E "error:|BUILD" || exit 1
  OUT=${OUT:A}
  # After a run that was killed or crashed (any worktree's: they share the bundle ID), AppKit
  # asks with a modal alert whether to reopen windows, and the renderer waits on it until the
  # timeout. Ignoring saved state skips the question.
  TZ=UTC LADLE_SHOTS_DIR=$OUT timeout 600 \
    "${DERIVED_DATA:-build}/Build/Products/Debug-maccatalyst/LadleShots.app/Contents/MacOS/LadleShots" -ApplePersistenceIgnoreState YES 2>/dev/null
  rc=$?
  ls "$OUT" | wc -l | xargs echo "files in $OUT:"
  # A renderer that crashes partway leaves the shots before the crash: a count alone hides it.
  (( rc == 0 )) || { echo "LadleShots exited $rc before the last shot" >&2; exit $rc; }
  exit
fi

if [[ $ACTION == smoke ]]; then
  OUT=${2:?usage: DEST=... build.sh smoke <dir>}
  [[ $DEST == *id=* ]] || { echo "set DEST='platform=iOS Simulator,id=<udid>'" >&2; exit 1; }
  [[ -f Config/Domains.xcconfig ]] || cp Config/Domains.example.xcconfig Config/Domains.xcconfig
  xcodegen generate -q
  scripts/associated-domains.sh
  xcrun simctl uninstall "${DEST##*id=}" app.ladle.ios 2>/dev/null
  OUT=${OUT:A}
  RESULT="$OUT/smoke.xcresult"
  rm -rf "$RESULT"
  mkdir -p "$OUT"
  xcodebuild -project Ladle.xcodeproj -scheme LadleLiveSmoke -destination "$DEST" \
    -derivedDataPath "${DERIVED_DATA:-build}" -resultBundlePath "$RESULT" test 2>&1 \
    | grep -E "error:|BUILD|Test Case.*(passed|failed)|Executed|TEST|XCTAssert"
  STATUS=${pipestatus[1]}
  xcrun xcresulttool export attachments --path "$RESULT" --output-path "$OUT" >/dev/null 2>&1
  ls "$OUT" | grep -c png | xargs echo "screenshots in $OUT:"
  exit $STATUS
fi

if [[ $ACTION == test && -z $NO_FIXTURE_CHECK ]]; then
  scripts/sync-fixtures.sh --check || exit 1
  tools/design/tokens.py --check || exit 1
  tools/design/theme-goldens.py --check || exit 1
  tools/design/fonts.py --check || exit 1
  tools/design/emoji.py --check || exit 1
fi

[[ -f Config/Domains.xcconfig ]] || cp Config/Domains.example.xcconfig Config/Domains.xcconfig
xcodegen generate -q
scripts/associated-domains.sh

if [[ -z $DEST ]]; then
  if timeout 30 xcrun simctl list devices available 2>/dev/null | grep -q 'Ladle iPhone'; then
    DEST='platform=iOS Simulator,name=Ladle iPhone'
  elif [[ $ACTION == test ]]; then
    echo "no 'Ladle iPhone' simulator; create one or set DEST" >&2
    exit 1
  else
    DEST='generic/platform=iOS Simulator'
  fi
fi

xcodebuild -project Ladle.xcodeproj -scheme "$SCHEME" -destination "$DEST" \
  -derivedDataPath "${DERIVED_DATA:-build}" "$ACTION" 2>&1 \
  | grep -E "error:|warning: [^C]|BUILD|Test Case.*(passed|failed)|Test Suite.*(passed|failed)|Executed|TEST" \
  | grep -v "Could not read serialized" | head -"${LINES_MAX:-200}"
