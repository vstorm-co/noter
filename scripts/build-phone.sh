#!/bin/sh
# Builds or tests the iPhone app in a simulator: scripts/build-phone.sh [build|test]. Run build-core.sh first.
# DEVICE is the name or the id of a simulator.
set -eu
cd "$(dirname "$0")/../apple"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
xcodegen generate -q
# A simulator needs no certificate. A device does, and that is chosen in Xcode.
case "${DEVICE:=iPhone 17}" in *-*-*-*-*) device="id=$DEVICE" ;; *) device="name=$DEVICE" ;; esac
xcodebuild -project Noter.xcodeproj -scheme NoterPhone -configuration "${CONFIGURATION:-Debug}" -destination "platform=iOS Simulator,$device" \
  -derivedDataPath ../build/phone -skipPackagePluginValidation CODE_SIGN_IDENTITY=- "${@:-build}" >../build-phone.log 2>&1 && status=0 || status=$?
grep -E '^/.*(error|warning): |^(xcodebuild: )?error:|✘|✔ Test |\*\* ' ../build-phone.log | grep -v SourcePackages | cut -c1-260 | sort -u
exit "$status"
