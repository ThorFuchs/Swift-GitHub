#!/bin/sh
# Builds the DocC archives of all modules with the installed toolchain and
# fails on warnings.
# Usage: Tools/build-docc.sh [output-directory]
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
output=${1:-"$root/.build/docc"}
cd "$root"
scratch="$root/.build/docc-work"
swift package --scratch-path "$scratch" dump-symbol-graph --skip-synthesized-members
if command -v docc >/dev/null 2>&1; then
    docc_command=docc
else
    docc_command=$(xcrun --find docc)
fi
mkdir -p "$output"
for module in GitHubAPI GitHubWorkspace; do
    graph=$(find "$scratch" -type f -name "$module.symbols.json" -print -quit)
    if [ -z "$graph" ]; then
        printf 'Symbol graph for %s not found\n' "$module" >&2
        exit 1
    fi
    graphs=$(mktemp -d "${TMPDIR:-/tmp}/swift-github-docc.XXXXXXXX")
    cp "$graph" "$graphs/"
    for extension in "$(dirname "$graph")/$module"@*.symbols.json; do
        if [ -f "$extension" ]; then cp "$extension" "$graphs/"; fi
    done
    "$docc_command" convert "Sources/$module/$module.docc" --additional-symbol-graph-dir "$graphs" \
        --fallback-display-name "$module" --fallback-bundle-identifier "io.github.thorfuchs.$module" \
        --fallback-bundle-version 0.0.0 --output-path "$output/$module.doccarchive" --warnings-as-errors
    rm -rf "$graphs"
    printf 'Documentation archive: %s/%s.doccarchive\n' "$output" "$module"
done
