#!/bin/bash
# Takes the pictures in the README: docs/light.png and docs/dark.png. They show example threads on
# a server of their own, so nothing of yours is in them. Takes about a minute the first time.
# To start over, stop that server and remove .dev/showcase.
set -euo pipefail
cd "$(dirname "$0")/.."
data=.dev/showcase
probe=.build/debug/o2probe
swift build
export O2_SESSION="$PWD/$data/session"
id() { uuidgen | tr 'A-Z' 'a-z'; }
call() { "$probe" call "$1" "$2"; }
command() { call orchestration.dispatchCommand "{\"type\":\"$1\",\"commandId\":\"$(id)\",\"threadId\":\"$2\"${3:+,$3}}" > /dev/null; }

if ! curl -s -o /dev/null http://127.0.0.1:4775; then
  mkdir -p $data
  nohup dev/serve.sh showcase 4775 > $data/server.log 2>&1 &
  until curl -s -o /dev/null http://127.0.0.1:4775; do sleep 0.3; done
fi
if [ ! -e $data/filled ]; then
  until link=$(dev/pair.sh --print showcase 2> /dev/null); do sleep 1; done
  "$probe" pair "$link" > /dev/null
  printf '#!/bin/sh\nFAKE_SCENES="%s/dev/fake-answers/scenes.json" exec node "%s/dev/fake-codex.mjs" "$@"\n' "$PWD" "$PWD" > $data/agent
  chmod +x $data/agent
  mkdir -p $data/fake-home
  call server.updateSettings '{"patch":{"environmentName":"MacBook Pro"}}' > /dev/null
  for driver in claudeAgent codex; do
    call server.updateSettings "{\"patch\":{},\"providerInstanceMutation\":{\"operation\":\"upsert\",\"instanceId\":\"$driver\",\"instance\":{\"driver\":\"$driver\",\"enabled\":false}}}" > /dev/null
  done
  call server.updateSettings "{\"patch\":{},\"providerInstanceMutation\":{\"operation\":\"upsert\",\"instanceId\":\"fake\",\"instance\":{\"driver\":\"codex\",\"displayName\":\"Codex\",\"enabled\":true,\"config\":{\"binaryPath\":\"$PWD/$data/agent\",\"homePath\":\"$PWD/$data/fake-home\"}}}}" > /dev/null
  project() { # name branch emoji
    git init -q -b main "$data/sandbox/$1"
    git -C "$data/sandbox/$1" -c user.name=Dev -c user.email=dev@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m "Start $1"
    git -C "$data/sandbox/$1" checkout -q -B "$2"
    local p; p=$(id)
    call projects.mutate "{\"type\":\"project.create\",\"commandId\":\"$(id)\",\"projectId\":\"$p\",\"title\":\"$1\",\"workspaceRoot\":\"$PWD/$data/sandbox/$1\",\"createdAt\":\"$(date -u +%Y-%m-%dT%H:%M:%S.000Z)\"}" > /dev/null
    call projects.mutate "{\"type\":\"project.update\",\"commandId\":\"$(id)\",\"projectId\":\"$p\",\"projectIcon\":{\"kind\":\"emoji\",\"emoji\":\"$3\"}}" > /dev/null
    echo "$p"
  }
  launch() { # project title prompt mode
    call orchestration.launchThread "{\"commandId\":\"$(id)\",\"creationSource\":\"web\",\"projectId\":\"$1\",\"title\":\"$2\",\"modelSelection\":{\"instanceId\":\"fake\",\"model\":\"fake-large\"},\"runtimeMode\":\"${4:-full-access}\",\"interactionMode\":\"default\",\"workspaceStrategy\":{\"type\":\"root\"},\"initialMessage\":{\"text\":\"$3\",\"attachments\":[]}}" | grep -oE '"threadId":"[^"]+' | head -1 | cut -d'"' -f4
  }
  harbor=$(project harbor offline-queue 🐢)
  notes=$(project fieldnotes main 📓)
  shop=$(project market checkout 🍋)
  sleep 4 # the server checks a new agent before it accepts threads for it
  changelog=$(launch "$notes" "Bring the changelog up to date" "Bring the changelog up to date.")
  launch "$shop" "Fix the flaky checkout test" "The checkout test fails about one time in ten. Find out why." > /dev/null
  launch "$notes" "Rewrite the quickstart guide" "Rewrite the quickstart guide so that it fits on one page." > /dev/null
  launch "$harbor" "Decide how conflicts resolve" "What happens when two devices edit the same note?" > /dev/null
  launch "$shop" "Move the search index" "Move the search index to the new table." approval-required > /dev/null
  launch "$notes" "Add keyboard shortcuts" "Add keyboard shortcuts for moving between notes." > /dev/null
  launch "$shop" "Make search faster" "Search feels slow with many products. Make it faster." > /dev/null
  sync=$(launch "$harbor" "Sync offline edits" "Notes typed offline are lost on reload. Keep the edits, and sync them when we are back online.")
  sleep 8
  command thread.settle "$changelog"
  command thread.pin "$sync"
  touch $data/filled
fi
mkdir -p docs
# The window's buttons take their colours when the look changes, so each starts out as the other.
for looks in "dark light" "light dark"; do
  set -- $looks
  dev/studio.sh "$1;active;wait:0.3;$2;thread:Sync offline edits;shelf:working;wait:3;portrait:docs/$2.png"
done
