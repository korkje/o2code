#!/bin/bash
# Works on one part of the app (a folder in Sources/Features) apart from the others: its own build
# folder, its own T3 server and data. The app it builds has just that part and the message box.
#
#   dev/feature.sh Files build
#   dev/feature.sh Files test
#   dev/feature.sh Files server           # starts, pairs and fills a T3 server for it; safe to repeat
#   dev/feature.sh Files studio 'dark;wait:2;thread:Sync;wait:2;shot:.dev/shots/Files-1.png'
#   dev/feature.sh Files probe call server.getConfig '{}'
#   dev/feature.sh Files stop             # stops its server
set -euo pipefail
cd "$(dirname "$0")/.."
name=$1 action=$2
shift 2
[ -d "Sources/Features/$name" ] || { echo "No Sources/Features/$name" >&2; exit 1; }
if [ "$name" = Composer ]; then export O2_ONLY=Composer; else export O2_ONLY="$name,Composer"; fi
# O2_WITH=Issues,Usage builds those parts in too, for someone who has several.
[ -z "${O2_WITH:-}" ] || O2_ONLY+=",$O2_WITH"
scratch=".build/features/$name"
data=".dev/$name"
# A part keeps its first port. A new one takes the next that no other part has.
if [ -f "$data/port" ]; then port=$(cat "$data/port"); else
  port=4801
  while cat .dev/*/port 2>/dev/null | grep -qx "$port"; do port=$((port + 1)); done
  # Taken here and now, so two parts starting together do not get the same one.
  mkdir -p "$data"
  echo "$port" > "$data/port"
fi
# Calls that act on real accounts or cost money. The app and the probe refuse them under this script.
block=$(for m in comment replyToThread requestReviewers runAction setFilesViewed setLabels setReaction setThreadResolution submitReview update updateComment generateReviewGuide; do printf 'pullRequests.%s,' $m; done)
block+=$(for m in comment create react setState update; do printf 'issues.%s,' $m; done)
block+="issueTrackers.connect,sourceControl.star,sourceControl.publish*,sourceControl.signIn*,provider.auth.*,provider.install.*,provider.mcpSignIn.*"
block+=",provider.uploadFeedback,provider.consumeResetCredit,server.updateServer*,server.updateProvider,server.commitDesktopUpdate,mcpGateway.signIn.*,cloud.*,secrets.*,guestShare.*"
# This one has a project that points at a public repo, so it may not push at all.
[ "$name" = PullRequests ] && block+=",git.runStackedAction"
export O2_BLOCK="$block"
build() { swift build --scratch-path "$scratch" --product "$1" 2>&1 | grep -E "error|warning:|Compiling|Build" | grep -v "^\[" || true; }
probe="$scratch/debug/o2probe"
case "$action" in
  build) build O2Code ;;
  test) swift test --scratch-path "$scratch" "$@" 2>&1 | grep -vE "^\[|^◇|^↳" | tail -40 ;;
  server)
    build o2probe
    mkdir -p "$data"
    if ! curl -s -o /dev/null -m 2 "http://127.0.0.1:$port/"; then
      echo "$port" > "$data/port"
      nohup dev/serve.sh "$name" "$port" > "$data/server.log" 2>&1 < /dev/null &
      echo $! > "$data/pid"
      for _ in $(seq 40); do curl -s -o /dev/null -m 1 "http://127.0.0.1:$port/" && break; sleep 0.5; done
    fi
    if [ ! -f "$data/session" ]; then
      # It answers on its port a little before it can pair.
      for _ in $(seq 20); do link=$(dev/pair.sh --print "$name" 2>/dev/null) && break; sleep 0.5; done
      O2_SESSION="$data/session" "$probe" pair "$link"
      O2_PROBE="$probe" dev/seed.sh "$name"
    fi
    echo "T3 server for $name: http://127.0.0.1:$port, files in $data/sandbox" ;;
  studio)
    build O2Code
    [ -e "$data/app-session" ] || install -m 600 "$data/session" "$data/app-session"
    O2_SESSION="$PWD/$data/app-session" O2_EXE="$scratch/debug/O2Code" dev/studio.sh "$1" ;;
  probe) O2_SESSION="$data/session" "$probe" "$@" ;;
  stop) if [ -f "$data/pid" ]; then kill "$(cat "$data/pid")" 2>/dev/null || true; rm -f "$data/pid"; fi ;;
  *) echo "Unknown action $action" >&2; exit 1 ;;
esac
