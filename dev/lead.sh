#!/bin/bash
# Builds and tests the whole app apart from the parts being worked on, or with the ones named.
#   dev/lead.sh build [Files,Composer]
#   dev/lead.sh test
set -euo pipefail
cd "$(dirname "$0")/.."
export O2_ONLY=${2:-Files,Composer}
case "$1" in
  build) swift build --scratch-path .build/lead --product O2Code 2>&1 | grep -E "error|warning:|Build" | sort -u || true ;;
  test) swift test --scratch-path .build/lead --filter T3KitTests 2>&1 | grep -E "error|✘|Test run|failed" || true ;;
esac
