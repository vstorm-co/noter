# Releases and signing

## Publish a version

1. Move the entries in `CHANGELOG.md` from **Unreleased** to the new version and merge.
2. Publish a GitHub release with a tag such as `v0.1.0` on `main`.

`app-release.yml` then tests and builds the Mac app, signs it, has Apple notarize the app and the disk image, and attaches
the `.dmg` with its SHA-256 to the release. A missing credential stops it before the build.

## Credentials

They are secrets of the GitHub environment `apps-release`, with the same names as in AgenticOS:

| Secret | Contents |
|---|---|
| `APPLE_CERTIFICATE` | Developer ID Application certificate with its key, `.p12` in base64 |
| `APPLE_CERTIFICATE_PASSWORD` | password of that file |
| `APPLE_SIGNING_IDENTITY` | full name of the certificate, `Developer ID Application: …` |
| `APPLE_TEAM_ID` | team identifier |
| `APPLE_ID` | Apple account used for notarization |
| `APPLE_PASSWORD` | app-specific password of that account |

Set them without leaving the values in the shell history; `gh` asks for the value:

```bash
gh secret set APPLE_PASSWORD --repo vstorm-co/noter --env apps-release
```

## Sign on your own Mac

```bash
SIGNING_IDENTITY="Developer ID Application: …" scripts/package-mac.sh 0.1.0
```

This signs without notarization. Without `SIGNING_IDENTITY` the app is signed ad hoc, as in CI, and a downloaded copy
shows a warning.

## iPhone

The workflow **iPhone to TestFlight** archives the app on `main`, signs it and sends it to App Store Connect. It is started by hand with a version;
the build number is the number of the run. Nothing goes to the App Store by itself: choose the build there and send it for review.

Before the first time, in the Apple Developer account of the company:

1. Make an App Store Connect **team key** with the role Admin, which lets Xcode make the certificate and the profiles. Save its `.p8` file; it can be
   downloaded once.
2. Register the identifiers `co.vstorm.noter.ios`, `.share` and `.widgets`, the App Group `group.co.vstorm.noter` and the iCloud container
   `iCloud.co.vstorm.noter`. All three identifiers use the group, and the app uses the container.
3. Make the app record in App Store Connect with the first identifier.
4. Add to the environment `apps-release`: `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY`, the contents of the `.p8` file.

App Store Connect asks about encryption for each build. Noter has its own [encrypted sync](../encrypted-sync.md), so the company has to answer that.

`CHECK=1 scripts/release-phone.sh 0.3.0 1` makes an unsigned archive, which shows whether the app builds for a real iPhone.

The texts of the store are in `store/listing.md`. `scripts/store-pictures.py` takes screens of the app in a simulator and makes the pictures.

## Windows

CI builds unsigned installers (NSIS and MSI) and keeps them for 14 days. They are not part of a release.

Before publishing them, get an Authenticode code signing certificate for the company. It is separate from the Apple one. Its key
has to stay in hardware, so a `.pfx` file in a secret is no longer an option. There are two ways that work from CI:

- a cloud signing service such as Azure Artifact Signing, for companies that pass its check of identity
- an OV or EV certificate from an authority that offers cloud signing

Then set `bundle.windows.signCommand` in `desktop/src-tauri/tauri.conf.json` to the tool of that service, keep its credentials in
the environment `apps-release`, and sign both the program and the installers with a timestamp. A new certificate can still show SmartScreen
warnings until enough people have installed the app.

## Linux

CI builds a `.deb` and an AppImage. They need no certificate. For a release, publish their SHA-256 next to them.
