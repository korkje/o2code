#!/bin/bash
# Runs the app unseen against the dev server and does the given steps, for example:
#   dev/studio.sh 'dark;wait:2;thread:Sync offline;wait:2;shot:.dev/shots/thread.png'
# See Sources/O2Code/App/Studio.swift for the steps.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .dev/shots
exe=${O2_EXE:-$(swift build --show-bin-path)/O2Code}
O2_SESSION="$PWD/.dev/session" O2_STUDIO="wait:1.5;$1;quit" "$exe" 2>&1 | grep -v "^$" || true
