#!/bin/sh
# Builds the Rust core and its Swift bindings for the Mac app.
set -eu
cd "$(dirname "$0")/../core"
export MACOSX_DEPLOYMENT_TARGET=14.0
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
target=aarch64-apple-darwin
out=../apple/Generated
cargo build --release --lib --bin noter-mcp --target "$target"
rm -rf "$out" && mkdir -p "$out/headers"
cargo run --quiet --bin uniffi-bindgen -- generate --library "target/$target/release/libnoter_core.a" --language swift --out-dir "$out"
mv "$out"/*.h "$out/headers/"
mv "$out"/*.modulemap "$out/headers/module.modulemap"
xcodebuild -create-xcframework -library "target/$target/release/libnoter_core.a" -headers "$out/headers" \
  -output "$out/NoterCoreFFI.xcframework" >/dev/null
rm -rf "$out/headers"
cp "target/$target/release/noter-mcp" "$out/"
echo "Core ready in apple/Generated"
