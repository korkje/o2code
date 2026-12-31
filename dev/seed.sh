#!/bin/sh
# Points the dev server at the fake agent and fills it with example threads. Safe to run again.
# Takes the name of another dev server, as given to serve.sh.
set -e
cd "$(dirname "$0")/.."
data=".dev${1:+/$1}"
export O2_SESSION="$data/session"
probe=${O2_PROBE:-.build/debug/o2probe}
id() { uuidgen | tr 'A-Z' 'a-z'; }
settings() { $probe call server.updateSettings "$1" > /dev/null; }
# Real agents are switched off here, so a test turn can never spend from an account.
for driver in codex claudeAgent; do
  settings "{\"patch\":{},\"providerInstanceMutation\":{\"operation\":\"upsert\",\"instanceId\":\"$driver\",\"instance\":{\"driver\":\"$driver\",\"enabled\":false}}}"
done
mkdir -p "$data/fake-home"
settings "{\"patch\":{},\"providerInstanceMutation\":{\"operation\":\"upsert\",\"instanceId\":\"fake\",\"instance\":{\"driver\":\"codex\",\"displayName\":\"Fake\",\"enabled\":true,\"config\":{\"binaryPath\":\"$PWD/dev/fake-codex.mjs\",\"homePath\":\"$PWD/$data/fake-home\"}}}}"
now=$(date -u +%Y-%m-%dT%H:%M:%S.000Z)
# Each project is a repo of its own with a remote on this disk. Without that, git would find the
# o2code repo around it, and a test commit would land there.
repo() {
  mkdir -p "$data/sandbox/$1" "$data/remotes"
  [ -e "$data/sandbox/$1/.git" ] && return
  git init -q --bare -b main "$data/remotes/$1.git"
  (
    cd "$data/sandbox/$1"
    git init -q -b main
    git config user.name "Dev" && git config user.email "dev@example.invalid" && git config commit.gpgsign false
    mkdir -p src docs
    printf '# %s\n\nAn example project.\n' "$1" > README.md
    printf 'export function add(a: number, b: number) {\n  return a + b;\n}\n' > src/add.ts
    printf 'import { add } from "./add";\n\nconsole.log(add(1, 2));\n' > src/index.ts
    printf '# Notes\n\n- [ ] First\n- [x] Second\n' > docs/notes.md
    git add . && git commit -qm "Start $1"
    git remote add origin "$OLDPWD/$data/remotes/$1.git" && git push -qu origin main
  )
}
project() {
  repo "$1"
  p=$(id)
  $probe call projects.mutate "{\"type\":\"project.create\",\"commandId\":\"$(id)\",\"projectId\":\"$p\",\"title\":\"$1\",\"workspaceRoot\":\"$PWD/$data/sandbox/$1\",\"createdAt\":\"$now\"}" > /dev/null
  echo "$p"
}
launch() { # project title prompt mode
  $probe call orchestration.launchThread "{\"commandId\":\"$(id)\",\"creationSource\":\"web\",\"projectId\":\"$1\",\"title\":\"$2\",\"modelSelection\":{\"instanceId\":\"fake\",\"model\":\"fake-large\"},\"runtimeMode\":\"${4:-full-access}\",\"interactionMode\":\"default\",\"workspaceStrategy\":{\"type\":\"root\"},\"initialMessage\":{\"text\":\"$3\",\"attachments\":[]}}" | cut -c1-120
}
harbor=$(project harbor)
notes=$(project fieldnotes)
sleep 4 # the server checks a new agent before it accepts threads for it
launch "$harbor" "Sync offline edits on reconnect" "Notes typed offline are lost on reload. Queue edits locally and sync them when we reconnect. [tools]"
launch "$harbor" "Rate limit the public search endpoint" "Add a rate limit to the public search endpoint. [tools] [approval]" approval-required
launch "$harbor" "Decide how conflicts resolve" "What happens when two devices edit the same note? [question]"
launch "$harbor" "Plan the badge for waiting edits" "Plan a badge for edits that are waiting. [plan] [long=20]"
launch "$notes" "Rewrite the quickstart guide" "Rewrite the quickstart guide."
launch "$notes" "Fix the flaky checkout test" "Fix the flaky checkout test. [fail]"
launch "$notes" "A very long answer" "Write a very long answer. [long=6000] [rate=3000]"
