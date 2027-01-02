# AGENTS.md: Noter

Instructions for coding agents in this repository. `CLAUDE.md` links here; edit this file. Current user instructions
take precedence.

## What this is

A fast, local-first notebook. Notes are plain `.md` files in a folder the user chooses. A Rust core holds the rules; the
Mac app is SwiftUI with an AppKit text view (TextKit 1), the iPhone app the same with UIKit. The Windows and Linux app
is Tauri 2 with CodeMirror 6. Android comes later. No web app.

`docs/PLAN.md` is the only planning file: scope, data rules, design, milestones. Read the section you are changing.

## Where things are

| Path | Contents |
|---|---|
| `core/src/lib.rs` | `Noter`, the only entry point to the core; each method is a use case |
| `core/src/{vault,parse,property,task,board,index,history,trash,merge,git}.rs` | one concern each; they do not use each other's storage |
| `core/src/sync/` | encrypted sync, experimental; `docs/encrypted-sync.md` is its design, change both together |
| `core/protocol`, `core/server` | messages between the core and the sync server; the server, which knows no key |
| `core/src/bin/noter-mcp.rs` | MCP server for agents, built into the app; uses `Noter` like any other client |
| `core/tests/` | behaviour through the public API, including a real Git remote |
| `apple/Shared/NotesModel.swift`, `Document.swift` | both apps: the open folder and note, autosave, conflicts |
| `apple/Shared/FileAccess.swift` | both apps: file coordination, downloads and versions of a synced folder |
| `apple/Shared/MarkdownEngine.swift`, `MarkdownStyle.swift`, `MarkdownTable.swift`, `MarkdownLayout.swift`, `MarkdownEdit.swift`, `Lists.swift`, `Outline.swift` | both apps: how Markdown looks and is edited, headings and folding |
| `apple/Shared/SeveralNotes.swift` | both apps: moving, tagging and deleting notes with undo, `noter://` addresses |
| `apple/Shared/BoardState.swift`, `Cards.swift`, `Tasks.swift`, `Events.swift`, `Reminders.swift` | both apps: boards, tasks, events, reminders |
| `apple/iPhone/PhoneModel.swift`, `VaultStore.swift` | the iPhone app: screens on top of each other; the chosen folder and its bookmark |
| `apple/iPhone/NoteEditor.swift`, `*Screen.swift` | the iPhone app: the editor and the screens |
| `apple/Group`, `apple/iPhone/Filing.swift` | what the iPhone app and its extensions share: a snapshot for them, an inbox that the app files through the core. Extensions never open the notes |
| `apple/Share`, `apple/Widgets` | the share menu; widgets and the Live Activity of a recording |
| `apple/Mac/AppModel.swift` | the Mac app: places, panels, Git, terminal, file watching |
| `apple/Mac/EditorView.swift`, `MarkdownTextView.swift`, `Caret.swift`, `SlashMenu.swift` | the editor |
| `apple/Mac/Board.swift`, `BoardColumn.swift`, `BoardCard.swift`, `CardFields.swift`, `Today.swift` | boards and tasks |
| `apple/Mac/CalendarView.swift`, `apple/Shared/CalendarLayout.swift` | the calendar: screen, days and overlapping times |
| `apple/Shared/Recorder.swift`, `AudioCapture.swift`, `AudioDevices.swift`, `RecordingParts.swift`; `RecordingBar.swift` of each app | recording: states and silence, sound from the microphone and the Mac, the bar |
| `apple/Shared/AIService.swift`, `Keychain.swift` | every service for speech and language, its keys and address |
| `apple/Shared/Transcriber.swift`, `SpeechPieces.swift`, `LocalSpeech.swift`, `CloudSpeech.swift`, `SpeechServices.swift` | the contract for transcription, models on the device, services |
| `apple/Shared/LanguageModels.swift`, `Summary.swift`; `apple/Mac/IntelligenceSettings.swift` | the contract for language models, the instructions for summaries, the AI page |
| `apple/Shared/Meetings.swift`, `Transcription.swift`, `Transcript.swift`; `RecordingSettings.swift` of each app | recordings and transcripts in notes, waiting work, Markdown, settings |
| `apple/Mac/Files.swift`, `Export.swift` | files in folders and in notes, dropping them; PDF, Markdown and print |
| `apple/Mac/Press.swift` | how buttons and menus answer to a press, swipes, widths of panes |
| `apple/Shared/CodeColors.swift` | colours of code blocks |
| `apple/Mac/QuickCapture.swift` | global shortcut, capture window, menu bar icon |
| `apple/Mac/Properties.swift` | properties above a note, with suggestions |
| `apple/Mac/GraphView.swift`, `GraphCanvas.swift`, `apple/Shared/GraphLayout.swift`, `GraphDrawing.swift` | the graph: screen, drawing, places of notes |
| `apple/Shared/Playback.swift`, `MeetingNotes.swift` | both apps: listening to recordings, notes made from calendar events |
| `apple/Shared/Shortcuts.swift` | both apps: actions for Siri, Spotlight and the Shortcuts app |
| `apple/Shared/Language.swift`, `Resources/pl.lproj` | text for the user |
| `apple/Shared/Palette.swift`, `apple/Mac/Theme.swift`, `Settings.swift` | colours; glass; the settings page |
| `apple/Mac/Welcome.swift` | the first screen and the first note |
| `apple/Mac/MainView.swift`, `SidebarSection.swift` | the window, the sidebar, lists |
| `desktop/src-tauri/src/commands.rs`, `desk.rs`, `policy.rs`, `windows.rs`, `quick.rs` | Windows and Linux: thin commands over `Noter`, the open folder, what may open, windows and tray, quick capture |
| `desktop/src/model/`, `editor/`, `ui/` | Windows and Linux: state and saving, the CodeMirror editor, screens in Preact |
| `desktop/src/api/contract.gen.ts` | types of the core for TypeScript, written by `cargo test` |
| `desktop/tests/`, `desktop/e2e/` | logic, and the built pages with the real commands |
| `store/`, `scripts/store-pictures.py`, `scripts/release-phone.sh` | App Store texts and pictures; TestFlight |
| `apple/project.yml` | source of the Xcode project |
| `apple/Generated`, `apple/*.xcodeproj`, `build`, `dist` | generated, never edited or committed |

## Commands

```bash
scripts/build-core.sh                          # after any change in core/
scripts/build-app.sh test                      # app tests; full output in build.log
scripts/build-phone.sh test                    # iPhone app in a simulator; DEVICE chooses it
CONFIGURATION=Release scripts/build-app.sh     # the app
(cd core && cargo fmt --check && cargo clippy --all-targets --locked -- -D warnings && cargo test --locked)
uvx --with-requirements docs/requirements.txt mkdocs build --strict
scripts/notices.py                             # after changing a dependency; `scripts/notices.py desktop` for desktop/
(cd desktop && npm run check && npm test && npm run web:build && npm run e2e)
(cd desktop/src-tauri && cargo fmt --check && cargo clippy --all-targets --locked -- -D warnings && cargo test --locked)
```

Try the app on a copy of notes: `open -n build/Build/Products/Release/Noter.app --args -vaultPath /path/to/copy`.

## Rules that protect notes

- A save compares the loaded text, the new text and the text on disk. Never overwrite a file that changed meanwhile.
- Write through a temporary file and a rename. Save the previous text to the history first.
- Refuse paths outside the vault. Never run code or Git hooks from it.
- Delete means trash. Permanent deletion is a separate, confirmed action.
- An index error must not stop reading or saving a note.
- Never force-push, rebase or reset the user's repository. Store no passwords or tokens.

## Code

- Rules belong in the core, presentation and timing in Swift. Do not repeat a rule in Swift.
- Code goes to `apple/Shared` only when both apps use it. `git` does not exist on iOS, so the iPhone app never calls the Git methods.
- Swift code is isolated to the main actor by default. A type whose callbacks arrive on another queue has to be
  `nonisolated`; the app crashed on that once (`FolderWatcher`).
- Typing speed is a feature. Do not copy the whole text or restyle the whole note on a key press. `longNoteStaysFast` holds
  the limits; do not raise them to make a change pass.
- Text for the user goes through `tr("English text")` with a Polish line in `Localizable.strings`. `/` commands keep words in
  both languages. Dates use `Language.current.locale`.
- Design: neutral greys, one blue accent, system font. Take colours from `Palette.swift`. The iPhone app uses
  text styles, so that text follows the system size, and targets of at least 44 pt.
- No speculative abstractions, unused code or silent fallbacks. Comments say why.

## Changes

- New behaviour comes with tests; a bug fix comes with a test that fails without it.
- Work on a branch and open a pull request. `main` is protected and takes squash merges.
- Update `docs/` when the user sees a difference, and `CHANGELOG.md` under **Unreleased**.
- Never commit certificates, keys, `.env` files or real notes. Do not add AI attribution to commits or pull requests.
