#!/bin/sh
# Builds the DocC archive with the installed toolchain and fails on warnings.
# Usage: Tools/build-docc.sh [output-directory]
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
output=${1:-"$root/.build/docc"}
cd "$root"
scratch="$root/.build/docc-work"
swift package --scratch-path "$scratch" dump-symbol-graph --skip-synthesized-members
graph=$(find "$scratch" -type f -name 'GitHubAPI.symbols.json' -print -quit)
if [ -z "$graph" ]; then
    printf '%s\n' 'Symbol graph for GitHubAPI not found' >&2
    exit 1
fi
if command -v docc >/dev/null 2>&1; then
    docc_command=docc
else
    docc_command=$(xcrun --find docc)
fi
graphs=$(mktemp -d "${TMPDIR:-/tmp}/swift-github-docc.XXXXXXXX")
trap 'rm -rf "$graphs"' EXIT HUP INT TERM
cp "$graph" "$graphs/"
for extension in "$(dirname "$graph")"/GitHubAPI@*.symbols.json; do
    if [ -f "$extension" ]; then cp "$extension" "$graphs/"; fi
done
mkdir -p "$output"
"$docc_command" convert Sources/GitHubAPI/GitHubAPI.docc --additional-symbol-graph-dir "$graphs" \
    --fallback-display-name GitHubAPI --fallback-bundle-identifier io.github.thorfuchs.GitHubAPI \
    --fallback-bundle-version 0.0.0 --output-path "$output/GitHubAPI.doccarchive" --warnings-as-errors
printf 'Documentation archive: %s/GitHubAPI.doccarchive\n' "$output"
