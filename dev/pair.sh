#!/bin/sh
# Pairs o2probe with the dev server, or prints a link for the app with --print [server name].
cd "$(dirname "$0")/.." || exit 1
link=$("$HOME/.t3/bin/t3" pair --base-dir "$PWD/.dev${2:+/$2}/t3-home" --ttl 1h --label "o2code dev" 2>&1 | grep -oE 'http://[^ ]*#token=[A-Za-z0-9_-]+' | head -1)
[ -n "$link" ] || { echo "No dev server. Start it with dev/serve.sh" >&2; exit 1; }
if [ "$1" = "--print" ]; then echo "$link"; else .build/debug/o2probe pair "$link"; fi
