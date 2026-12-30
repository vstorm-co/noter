# Architecture

```text
SwiftUI views and the AppKit text view     apple/Mac
        |
AppModel: screen state, autosave, file watching
        |
UniFFI bindings (generated)                apple/Generated
        |
Noter: the only entry point                core/src/lib.rs
        |
vault  parse  task  board  index  history  trash  merge  git
```

- **Rules live in the core.** Files, links, search, history, merging and Git are written once in Rust, for every
  platform. Swift owns presentation, system permissions and timing.
- **Files are the truth.** The index can be deleted and is rebuilt.
- **A save compares three texts:** what the editor loaded, what the user wrote and what is on disk now. Separate edits
  are merged. Overlapping ones become a conflict and nothing is written.
- **Writes are atomic.** Text goes to a temporary file in the same folder, which then replaces the original.
- **The editor uses TextKit 1.** Its glyph API can hide Markdown markers without changing the text. Only edited lines
  are styled again.

## Recording

- **Sound is written as a stream of AAC packets**, outside the notes folder. Whatever ends the app, the packets before it stay
  readable. An m4a file is unreadable until it is closed, so it is made at the end by copying the packets.
- **Audio callbacks only copy samples** into memory set aside before. A timer on another queue mixes, encodes and writes.
- **`Transcriber` is the whole contract with a service:** a file goes in, sentences with times come out, or a `SpeechProblem`.
  An engine that knows only text implements the smaller `SpeechEngine`, and Noter supplies times and speakers.

## Text for the user

Write it in English inside `tr("…")` and add the Polish version to `apple/Mac/Resources/pl.lproj/Localizable.strings`.
A test fails when a translation is missing or no longer used.

The [plan](https://github.com/vstorm-co/noter/blob/main/docs/PLAN.md) has the full scope, the data rules and the risks.
