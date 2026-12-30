#!/bin/sh
# A T3 server for development, with its own data folder and port. Never touches ~/.t3.
root="$(cd "$(dirname "$0")/.." && pwd)"
app="/Applications/T3 Code (Beta).app/Contents"
mkdir -p "$root/.dev/t3-home" "$root/.dev/sandbox"
cd "$root/.dev/sandbox" || exit 1
exec env -i HOME="$HOME" USER="$USER" SHELL=/bin/zsh LANG=en_US.UTF-8 \
  PATH="/opt/homebrew/bin:$HOME/Library/pnpm:/usr/bin:/bin:/usr/sbin:/sbin" \
  T3CODE_HOME="$root/.dev/t3-home" ELECTRON_RUN_AS_NODE=1 \
  "$app/MacOS/T3 Code (Beta)" "$app/Resources/app.asar/apps/server/dist/bin.mjs" \
  serve --port 4773 --host 127.0.0.1 --base-dir "$root/.dev/t3-home" "$PWD"
