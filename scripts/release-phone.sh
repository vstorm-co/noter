#!/bin/sh
# Archives the iPhone app, signs it and sends it to TestFlight: scripts/release-phone.sh VERSION BUILD. Run build-core.sh first.
# Needs APPLE_TEAM_ID, ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH, the path of the App Store Connect key (.p8).
# With CHECK=1 it only makes an unsigned archive, which shows whether the app builds for a real iPhone.
set -eu
version="${1:?version, such as 0.3.0}" number="${2:?build number, higher than the last one sent}"
cd "$(dirname "$0")/../apple"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
archive="$PWD/../build/NoterPhone.xcarchive"
xcodegen generate -q
rm -rf "$archive"

archive() {
  if ! xcodebuild archive -project Noter.xcodeproj -scheme NoterPhone -configuration Release -destination 'generic/platform=iOS' \
    -archivePath "$archive" -derivedDataPath ../build/phone-release -skipPackagePluginValidation \
    MARKETING_VERSION="$version" CURRENT_PROJECT_VERSION="$number" "$@" >../build-phone-release.log 2>&1; then
    grep -E 'error:' ../build-phone-release.log | sort -u >&2
    exit 1
  fi
}

if [ "${CHECK:-}" = 1 ]; then
  archive CODE_SIGNING_ALLOWED=NO
  echo "Unsigned archive in build/NoterPhone.xcarchive"
  exit
fi

: "${APPLE_TEAM_ID:?}" "${ASC_KEY_ID:?}" "${ASC_ISSUER_ID:?}" "${ASC_KEY_PATH:?}"
# Xcode makes the certificate and the profiles itself with this key.
sign() { "$@" -allowProvisioningUpdates -authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID"; }
sign archive DEVELOPMENT_TEAM="$APPLE_TEAM_ID" CODE_SIGN_STYLE=Automatic

options=$(mktemp)
trap 'rm -f "$options"' EXIT
cat >"$options" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>teamID</key><string>$APPLE_TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
PLIST
sign xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" -exportPath ../build/phone-export
echo "Version $version ($number) is in App Store Connect. TestFlight shows it after Apple has processed it."
