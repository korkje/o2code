#!/bin/bash
# Builds "O2 Code.app" in the repo root. `dev/bundle.sh install` also copies it to /Applications.
#
# Signs with a certificate from an Apple developer account when this Mac has one, else ad hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product O2Code
app="O2 Code.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/O2Code" "$app/Contents/MacOS/o2code"
cp dev/Info.plist "$app/Contents/Info.plist"
# The app compares its commit with GitHub to see whether there is something newer.
if commit=$(git rev-parse HEAD 2>/dev/null); then
  plutil -insert O2Commit -string "$commit" "$app/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "$(git rev-list --count HEAD)" "$app/Contents/Info.plist"
fi
cp Sources/O2Core/Resources/* "$app/Contents/Resources/"
if [ -f dev/AppIcon.icns ]; then cp dev/AppIcon.icns "$app/Contents/Resources/"; fi
identity=$(security find-identity -v -p codesigning | awk '/Developer ID Application|Apple Development/ {print $2; exit}')
codesign --force --options runtime --entitlements dev/O2.entitlements --sign "${identity:--}" "$app"
echo "Built $PWD/$app (${identity:+signed}${identity:-signed ad hoc})" | sed -E 's/signed[0-9A-F]{40}/signed/'
if [ "${1:-}" = install ]; then ditto "$app" "/Applications/$app"; echo "Installed /Applications/$app"; fi
