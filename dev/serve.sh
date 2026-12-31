#!/bin/sh
# A T3 server for development, with its own data folder and port. Never touches ~/.t3.
# `dev/serve.sh second 4774` runs another one beside it, to try several machines.
name="${1:-}"
port="${2:-4773}"
root="$(cd "$(dirname "$0")/.." && pwd)"
app="/Applications/T3 Code (Beta).app/Contents"
data="$root/.dev${name:+/$name}"
mkdir -p "$data/t3-home" "$data/sandbox"
cd "$data/sandbox" || exit 1
# It gets an empty home folder, so it sees nothing of the person's own: no agents' sign-ins, history
# or skills. Only pull requests need the person's `gh`, which wants the real one.
home="$data/home"
case "$name" in PullRequests) home="$HOME" ;; esac
mkdir -p "$data/home/.codex" "$data/home/.claude"
# T3_BIN runs another version than the installed one, for dev/t3-try.py.
if [ -n "$T3_BIN" ]; then set -- "$T3_BIN"; else set -- "$app/MacOS/T3 Code (Beta)" "$app/Resources/app.asar/apps/server/dist/bin.mjs"; fi
exec env -i HOME="$home" USER="$USER" SHELL=/bin/zsh LANG=en_US.UTF-8 \
  PATH="/opt/homebrew/bin:$HOME/Library/pnpm:/usr/bin:/bin:/usr/sbin:/sbin" \
  CODEX_HOME="$data/home/.codex" CLAUDE_CONFIG_DIR="$data/home/.claude" T3CODE_HOME="$data/t3-home" ELECTRON_RUN_AS_NODE=1 \
  "$@" \
  serve --port "$port" --host 127.0.0.1 --base-dir "$data/t3-home" "$PWD"
