#!/bin/bash
# Looks for code that builds and passes the tests but goes wrong in the app. See AGENTS.md.
cd "$(dirname "$0")/.."
if grep -rnE "TaskGroup\(of: \(" Sources --include=*.swift; then
  echo "A task group's child returns a tuple. Use a struct."; exit 1
fi
