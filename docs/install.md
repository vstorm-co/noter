# Install

Noter needs macOS 14 or later and a Mac with Apple silicon.

1. Download the `.dmg` from the [latest release](https://github.com/vstorm-co/noter/releases/latest).
2. Open it and drag **Noter** to **Applications**.
3. Open Noter. **Start with a new folder** makes a folder with a short note that shows the basics. **Open a folder with
   notes** uses one you have, such as an Obsidian vault; Noter moves nothing and renames nothing.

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

There is a [first version](desktop.md), but no download yet. You can [build it](develop/building.md#windows-and-linux).
