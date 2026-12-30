#!/bin/sh
# Builds or tests the Mac app: scripts/build-app.sh [build|test]. Run build-core.sh first.
set -eu
cd "$(dirname "$0")/../apple"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
[ -f Generated/noter-mcp ] || { echo "error: run scripts/build-core.sh first; the server for agents is missing" >&2; exit 1; }
xcodegen generate -q
# SwiftTerm is pinned in project.yml; its plugin only writes version information into the build folder.
# The packages are public. By default Xcode asks the keychain for a GitHub password before it downloads one.
# Ad-hoc signing with the hardened runtime refuses to load a test bundle, so only tests run without it.
[ "${1:-build}" = test ] && : "${CONFIGURATION:=Release}" && set -- "$@" ENABLE_TESTABILITY=YES ENABLE_HARDENED_RUNTIME=NO NOTER_ID_SUFFIX=.tests
xcodebuild -skipPackagePluginValidation -packageAuthorizationProvider netrc -project Noter.xcodeproj -scheme Noter -configuration "${CONFIGURATION:-Debug}" \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath ../build ONLY_ACTIVE_ARCH=YES "${@:-build}" >../build.log 2>&1 && status=0 || status=$?
grep -E '^/.*(error|warning): |^(xcodebuild: )?error:|✘|✔ Test |noter-timing|\*\* ' ../build.log | grep -v SourcePackages | cut -c1-260 | sort -u
exit "$status"
