# Install

Noter needs macOS 14 or later and a Mac with Apple silicon.

1. Download the `.dmg` from the [latest release](https://github.com/vstorm-co/noter/releases/latest).
2. Open it and drag **Noter** to **Applications**.
3. Open Noter and choose the folder with your notes. An empty folder is fine, and so is an existing Obsidian vault.

Releases are signed with a Developer ID certificate and notarized by Apple, so macOS opens them without a warning.
To check a download, put the `.sha256` file from the release beside it and run:

```bash
shasum -a 256 -c Noter-*.dmg.sha256
```

You can also [build Noter from source](develop/building.md).

## Update

Download the new version and replace the app in Applications. Noter does not update itself yet.

## Remove

Move Noter from Applications to the Trash. Your notes stay where they are. The search index and the version
history are in `~/Library/Application Support/Noter`; deleting that folder deletes the version history.

## iPhone

There is an [iPhone app](iphone.md), but no download yet. You can [build it](develop/building.md#iphone) with Xcode.

## Windows and Linux

There are no apps for these systems yet. The shared core is tested on Windows and Linux with every change.
