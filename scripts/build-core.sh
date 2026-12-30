#!/bin/sh
# Builds the Rust core and its Swift bindings for the Mac, the iPhone and its simulator.
# TARGETS limits it to some of them: TARGETS=aarch64-apple-darwin scripts/build-core.sh
set -eu
cd "$(dirname "$0")/../core"
export MACOSX_DEPLOYMENT_TARGET=14.0 IPHONEOS_DEPLOYMENT_TARGET=18.0
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
targets="${TARGETS:-aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim}"
out=../apple/Generated
rm -rf "$out" && mkdir -p "$out/headers"
set --
for target in $targets; do
  # Swift links the static library; the dynamic one is only for other systems.
  cargo rustc --release -p noter-core --lib --crate-type staticlib --target "$target"
  library="target/$target/release/libnoter_core.a"
  set -- "$@" -library "$library" -headers "$out/headers"
done
# The bindings are the same for every target.
cargo run --quiet --bin uniffi-bindgen -- generate --library "$library" --language swift --out-dir "$out"
mv "$out"/*.h "$out/headers/"
mv "$out"/*.modulemap "$out/headers/module.modulemap"
xcodebuild -create-xcframework "$@" -output "$out/NoterCoreFFI.xcframework" >/dev/null
rm -rf "$out/headers"
# The server for agents is part of the Mac app only.
case " $targets " in *" aarch64-apple-darwin "*)
  cargo build --release --bin noter-mcp --target aarch64-apple-darwin
  cp target/aarch64-apple-darwin/release/noter-mcp "$out/" ;;
esac
echo "Core ready in apple/Generated"
