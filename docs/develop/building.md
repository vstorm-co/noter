# Build from source

You need a Mac with Apple silicon, Xcode 26, [Rust](https://rustup.rs) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
git clone https://github.com/vstorm-co/noter.git && cd noter
brew install xcodegen
rustup target add aarch64-apple-darwin
TARGETS=aarch64-apple-darwin scripts/build-core.sh
CONFIGURATION=Release scripts/build-app.sh
open build/Build/Products/Release/Noter.app
```

`scripts/build-app.sh` writes the full output to `build.log`. The Xcode project is generated from `apple/project.yml`.
The first build downloads the Swift packages. One of them, FluidAudio, brings a text library of 94 MB that Noter does not use.

## iPhone

```bash
rustup target add aarch64-apple-darwin aarch64-apple-ios aarch64-apple-ios-sim
scripts/build-core.sh
scripts/build-phone.sh
```

This builds for the simulator `iPhone 17`; choose another with `DEVICE="iPhone 16" scripts/build-phone.sh`. The output is in
`build-phone.log`.

For your own phone, open `apple/Noter.xcodeproj`, choose the scheme `NoterPhone` and your team under *Signing & Capabilities*, and
run it. Outside the Vstorm team also change the bundle identifiers. XcodeGen writes the project again with every script, so the team has to be chosen again.

The app and its extensions share the App Group `group.co.vstorm.noter`. The simulator needs no account for it. A phone does: every
target has to be signed by a team that owns the group, so outside the Vstorm team also change its name in
`apple/Group/Group.entitlements` and `apple/Group/AppGroup.swift`. Without the group the app works, but nothing can be saved from other apps
and the widget stays empty.
The app uses no iCloud container.

## Try it on a copy

```bash
open -n build/Build/Products/Release/Noter.app --args -vaultPath "$HOME/Desktop/test-notes"
```

## Tests

```bash
(cd core && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test)
scripts/build-app.sh test
scripts/build-phone.sh test
```

The app tests include typing speed in a note of 10,000 lines. A letter has to take under 8 ms in 95 of 100 cases. Run
them on an idle Mac. CI prints these times without enforcing them, because its machines are too uneven.

## Documentation

```bash
uvx --with-requirements docs/requirements.txt mkdocs serve
```
