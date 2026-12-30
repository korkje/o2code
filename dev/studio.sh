#!/bin/bash
# Runs the app unseen against the dev server and does the given steps, for example:
#   dev/studio.sh 'dark;wait:2;thread:Sync offline;wait:2;shot:.dev/shots/thread.png'
# See Sources/O2Code/App/Studio.swift for the steps.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .dev/shots
exe=${O2_EXE:-$(swift build --show-bin-path)/O2Code}
# The app keeps its own copy, since it can hold several servers and o2probe reads just one.
session=${O2_SESSION:-$PWD/.dev/app-session}
[ -e "$session" ] || install -m 600 .dev/session "$session"
O2_SESSION="$session" O2_T3_HOME="$PWD/.dev/t3-home" O2_STUDIO="wait:1.5;$1;quit" "$exe" 2>&1 | grep -v "^$" || true
