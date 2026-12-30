#!/bin/sh
# Builds a disk image people can install: scripts/package-mac.sh VERSION
#
# SIGNING_IDENTITY   "Developer ID Application: …"; without it the app is signed ad hoc and macOS warns about it.
# APPLE_ID, APPLE_PASSWORD, APPLE_TEAM_ID   with all three, Apple notarizes the app and the disk image.
set -eu
cd "$(dirname "$0")/.."
version=${1:?usage: scripts/package-mac.sh VERSION}
identity=${SIGNING_IDENTITY:--}
app=build/Build/Products/Release/Noter.app
dmg=dist/Noter-$version-arm64.dmg
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

sign() {
  if [ "$identity" = - ]; then codesign --force --sign - "$@"; else codesign --force --timestamp --sign "$identity" "$@"; fi
}

notarize() {
  xcrun notarytool submit "$1" --apple-id "$APPLE_ID" --password "$APPLE_PASSWORD" --team-id "$APPLE_TEAM_ID" \
    --wait --timeout 20m --output-format json >"$work/result.json" || true
  [ "$(jq -r .status "$work/result.json")" = Accepted ] && return
  echo "error: Apple did not accept $(basename "$1")" >&2
  cat "$work/result.json" >&2
  id=$(jq -r '.id // empty' "$work/result.json")
  [ -z "$id" ] || xcrun notarytool log "$id" --apple-id "$APPLE_ID" --password "$APPLE_PASSWORD" --team-id "$APPLE_TEAM_ID" >&2
  exit 1
}

CONFIGURATION=Release scripts/build-app.sh build MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="${BUILD_NUMBER:-1}"
sign --options runtime --identifier co.vstorm.noter.mcp "$app/Contents/Helpers/noter-mcp"
sign --options runtime --entitlements apple/Noter.entitlements "$app"
codesign --verify --strict --deep "$app"
if [ -n "${APPLE_ID:-}" ]; then
  ditto -c -k --keepParent "$app" "$work/Noter.zip"
  notarize "$work/Noter.zip"
  xcrun stapler staple "$app"
fi

mkdir -p dist "$work/image"
ditto "$app" "$work/image/Noter.app"
ln -s /Applications "$work/image/Applications"
hdiutil create -quiet -ov -volname Noter -srcfolder "$work/image" -format UDZO "$dmg"
sign "$dmg"
if [ -n "${APPLE_ID:-}" ]; then
  notarize "$dmg"
  xcrun stapler staple "$dmg"
  spctl --assess --type open --context context:primary-signature -vv "$dmg"
fi
(cd dist && shasum -a 256 "$(basename "$dmg")" >"$(basename "$dmg").sha256")
echo "$dmg"
