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

## Windows and Linux

You need Rust, Node 22 and the [system libraries of Tauri](https://v2.tauri.app/start/prerequisites/): the C++ build tools on Windows, WebKitGTK 4.1 on
Linux. It also runs on a Mac, for development.

```bash
cd desktop
npm ci
npm run dev -- -- -- --vault /path/to/a/copy    # with reloading
npm run build                                   # installers for this system in src-tauri/target/release/bundle
```

Tests:

```bash
npm run check && npm test
(cd src-tauri && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test && cargo build --example bridge)
npx playwright install chromium webkit
npm run web:build && npm run e2e
```

The last ones open the built pages in a browser with the real commands behind them, on a temporary folder. They print how long a
letter takes in a note of 10,000 lines. `LOOK=/some/folder npm run e2e -- look` saves pictures of the main screens. After a change of the
types in `core/`, `cargo test` says if `src/api/contract.gen.ts` is out of date, and how to write it again. After
changing a dependency run `scripts/notices.py desktop`.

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
