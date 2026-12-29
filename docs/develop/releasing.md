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

## Windows

There is no Windows app yet, so there is nothing to sign. CI tests the shared core on Windows. When the app exists, its
installer needs an Authenticode certificate, which is separate from the Apple one.
