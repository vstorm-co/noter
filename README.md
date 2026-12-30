# Noter

A fast, local-first notebook for the Mac. Your notes are plain Markdown files in a folder you choose.

[Documentation](https://vstorm-co.github.io/noter/) · [Plan](docs/PLAN.md) · [Contributing](CONTRIBUTING.md)

**[Download for Mac](https://github.com/vstorm-co/noter/releases/latest)** (macOS 14 or later, Apple silicon)

> **Early version.** Keep a backup of your notes. "Noter" is a working name.

- **Editor:** Markdown styled as you type, lists that continue and renumber, a `/` menu for tasks, tables, dates and links
- **Your files:** any folder of `.md` files, also an existing Obsidian vault; no account, works offline
- **Boards and Today:** kanban boards, dated and repeating tasks, reminders
- **Connections:** `[[links]]`, backlinks, tags, properties, templates for folders, a graph, fast search
- **Safety:** version history, trash, merging when another program changes the same note
- **Meetings:** a calendar, recording of the microphone and the Mac, transcripts on this Mac or with your own key
- **Git sync:** optional, through your own repository
- **Agents:** Claude Code, Codex and Gemini CLI next to the note, with review and undo of their changes
- **Languages:** English and Polish

Planned: iPhone app in the App Store, then releases for Windows and Linux. The iPhone app and the [first Windows and Linux
version](docs/desktop.md) can already be built from source.

## Build

A Mac with Apple silicon, Xcode 26, Rust and XcodeGen:

```bash
brew install xcodegen
rustup target add aarch64-apple-darwin
scripts/build-core.sh
CONFIGURATION=Release scripts/build-app.sh
open build/Build/Products/Release/Noter.app
```

More in [Build from source](https://vstorm-co.github.io/noter/develop/building/).

## Licence

[Apache-2.0](LICENSE). Components from others are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
