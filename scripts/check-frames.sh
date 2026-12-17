#!/bin/zsh
# check-frames.sh: runs the ApronKit unit tests with every frame the client sends logged, then
# validates each against the schema at the commit scripts/SPEC pins (schema/apron.schema.json).
set -e
cd "$(dirname "$0")/.."
PIN=$(awk '$1 == "apron" { print $2 }' scripts/SPEC)
for SPEC in ${APRON_SPEC:-} $HOME/Developer/forks/apron-server-go/testdata/apron $HOME/.cache/apron-reference/shazow_apron.git; do
  git -C "$SPEC" cat-file -e "$PIN^{commit}" 2>/dev/null && break
done
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
git -C "$SPEC" show "${PIN}:schema/apron.schema.json" > "$TMP/schema.json"
LADLE_FRAME_LOG="$TMP/frames.jsonl" swift test --package-path Packages/ApronKit --filter ApronKitTests > "$TMP/test.log" 2>&1 || { grep -E "error:|Executed [0-9]+ tests" "$TMP/test.log" | sort -u | head -20; exit 1; }
uv run --quiet tools/validate-frames.py "$TMP/schema.json" "$TMP/frames.jsonl"
