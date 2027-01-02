#!/bin/bash
# Signs "O2 Code.app" in the given folder, has Apple check it, and packs it for a release: a disk image to
# download by hand, and a zip the app updates itself from.
#
#   KEY=AuthKey.p8 KEY_ID=… ISSUER=… dev/notarize.sh <folder>
set -euo pipefail
cd "$(dirname "$0")/.."
entitlements=$PWD/dev/O2.entitlements
look=$PWD/dev/image
cd "$1"
app="O2 Code.app"
identity=$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')
[ -n "$identity" ] || { echo "No Developer ID Application certificate."; exit 1; }

check() {
  local answer id
  answer=$(xcrun notarytool submit "$1" --key "$KEY" --key-id "$KEY_ID" --issuer "$ISSUER" --wait --timeout 30m --output-format json)
  echo "$answer"
  id=$(plutil -extract id raw - <<< "$answer")
  if [ "$(plutil -extract status raw - <<< "$answer")" != Accepted ]; then
    xcrun notarytool log "$id" --key "$KEY" --key-id "$KEY_ID" --issuer "$ISSUER"; exit 1
  fi
}

codesign --force --options runtime --timestamp --entitlements "$entitlements" --sign "$identity" "$app"
ditto -c -k --keepParent "$app" check.zip
check check.zip
rm check.zip
xcrun stapler staple "$app"
ditto -c -k --keepParent "$app" O2-Code.zip

mkdir image
ditto "$app" "image/$app"
ln -s /Applications image/Applications
# The layout of the window, made by dev/image/make.sh.
cp "$look/DS_Store" image/.DS_Store
cp "$look/background.tiff" image/.background.tiff
hdiutil create -quiet -volname "O2 Code" -srcfolder image -format UDZO O2-Code.dmg
rm -r image
codesign --timestamp --sign "$identity" O2-Code.dmg
check O2-Code.dmg
xcrun stapler staple O2-Code.dmg

spctl --assess --type execute --verbose "$app"
spctl --assess --type open --context context:primary-signature --verbose O2-Code.dmg
