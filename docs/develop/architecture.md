# Architecture

```text
SwiftUI views and the text view            apple/Mac (AppKit), apple/iPhone (UIKit)
        |
AppModel, PhoneModel: screens              apple/Mac, apple/iPhone
        |
NotesModel: open note, autosave, changes   apple/Shared
        |
FileAccess: file coordination, downloads   apple/Shared
        |
UniFFI bindings (generated)                apple/Generated
        |
Noter: the only entry point                core/src/lib.rs
        |
vault  parse  task  board  index  history  trash  merge  git  sync
```

- **Rules live in the core.** Files, links, search, history, merging and Git are written once in Rust, for every
  platform. Swift owns presentation, system permissions and timing.
- **Files are the truth.** The index can be deleted and is rebuilt.
- **A save compares three texts:** what the editor loaded, what the user wrote and what is on disk now. Separate edits
  are merged. Overlapping ones become a conflict and nothing is written.
- **Writes are atomic.** Text goes to a temporary file in the same folder, which then replaces the original.
- **The editor uses TextKit 1.** Its glyph API can hide Markdown markers without changing the text. Only edited lines
  are styled again. `MarkdownEngine` does this for both apps; each app has its own text view for keys, taps and menus.

## Two apps

`apple/Shared` has what both apps use: the model of the open folder, saving, the look and edits of Markdown, boards, tasks, events and
reminders. Code that only one app needs stays in its folder. Git and the terminal are only on the Mac, because iOS has no `git` program.

## The Windows and Linux app

`desktop` is a Tauri 2 app. Its Rust side has one short command for each use case of `Noter`, and adds only what belongs to a window: the
open folder, dialogs, the tray, the shortcut, watching files. The screens are TypeScript with Preact, which adds 5 kB, and the editor is
CodeMirror 6.

- **Types come from Rust.** A test writes the TypeScript types of the core, so both sides cannot drift apart.
- **The page is not trusted.** The content policy allows only files of the app, notes never become HTML, each window may call only the
  commands it needs, and the core checks every path. The capture window can add and not delete.
- **Only what is visible is styled.** The one thing known about the whole note is where blocks of code begin, and it is updated only
  around an edit.

## Synced folders

- On the iPhone, and on the Mac when the folder is in iCloud Drive, every read and write goes through `NSFileCoordinator`, and an
  `NSFilePresenter` tells about changes from outside. Other folders on the Mac are watched as before.
- A read does not wait for a download. The core reports a file without content as `NotDownloaded`, and never takes it for a deleted one.
  Swift asks the system for the file and reads the folder again when it arrives.
- `NSFileVersion` keeps versions of a note changed on two devices. The core merges them without a common origin: lines that only one
  version has stay, and lines that differ become a conflict. A version is marked as resolved only after its text is in the note or the
  user has chosen, and it is in the history before that.
- The iPhone keeps a security-scoped bookmark of the chosen folder. Its index and history are in Application Support, under an id.

## Encrypted sync

`core/src/sync` encrypts, merges and talks to a server through one trait, `SyncServer`. The server in `core/server` shares only the message
types in `core/protocol`, and no key. It is experimental and off; see [Encrypted sync](../encrypted-sync.md).

## Recording

- **Sound is written as a stream of AAC packets**, outside the notes folder. Whatever ends the app, the packets before it stay
  readable. An m4a file is unreadable until it is closed, so it is made at the end by copying the packets.
- **Audio callbacks only copy samples** into memory set aside before. A timer on another queue mixes, encodes and writes.
- **`Transcriber` is the whole contract with a service:** a file goes in, sentences with times come out, or a `SpeechProblem`.
  An engine that knows only text implements the smaller `SpeechEngine`, and Noter supplies times and speakers.

## Text for the user

Write it in English inside `tr("…")` and add the Polish version to `apple/Shared/Resources/pl.lproj/Localizable.strings`.
A test fails when a translation is missing or no longer used.

The [plan](https://github.com/vstorm-co/noter/blob/main/docs/PLAN.md) has the full scope, the data rules and the risks.
