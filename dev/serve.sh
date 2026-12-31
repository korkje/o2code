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
# With a folder named home in its data, the server takes that for the home folder and sees nothing
# of the person's own.
home="$HOME"
[ -d "$data/home" ] && home="$data/home"
exec env -i HOME="$home" USER="$USER" SHELL=/bin/zsh LANG=en_US.UTF-8 \
  PATH="/opt/homebrew/bin:$HOME/Library/pnpm:/usr/bin:/bin:/usr/sbin:/sbin" \
  T3CODE_HOME="$data/t3-home" ELECTRON_RUN_AS_NODE=1 \
  "$app/MacOS/T3 Code (Beta)" "$app/Resources/app.asar/apps/server/dist/bin.mjs" \
  serve --port "$port" --host 127.0.0.1 --base-dir "$data/t3-home" "$PWD"
