#!/bin/bash
# Builds "O2 Code.app" in the repo root. `dev/bundle.sh install` also copies it to /Applications.
#
# Signs with a certificate from an Apple developer account when this Mac has one, else ad hoc (always with O2_SIGN=-).
# With O2_RELEASE=1.2.3 the app is that version, and looks for the next one among the downloads on GitHub.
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
if [ -n "${O2_RELEASE:-}" ]; then
  plutil -replace CFBundleShortVersionString -string "$O2_RELEASE" "$app/Contents/Info.plist"
  plutil -insert O2Release -string "$O2_RELEASE" "$app/Contents/Info.plist"
fi
cp Sources/O2Core/Resources/* "$app/Contents/Resources/"
if [ -f dev/AppIcon.icns ]; then cp dev/AppIcon.icns "$app/Contents/Resources/"; fi
identity=${O2_SIGN:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit} /Apple Development/ && !other {other = $2} END {if (other) print other}' | head -1)}
identity=${identity:--}
codesign --force --options runtime --entitlements dev/O2.entitlements --sign "$identity" "$app"
echo "Built $PWD/$app ($([ "$identity" = - ] && echo "signed ad hoc" || echo signed))"
if [ "${1:-}" = install ]; then ditto "$app" "/Applications/$app"; echo "Installed /Applications/$app"; fi
