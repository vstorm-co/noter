# Noter: application plan

Status: 2026-12-30. "Noter" is a working name. This is the only planning file; it replaces `foundation.md` and `feature-proposals.md`.

## 1. Product

A fast, local-first notebook for macOS and iPhone, with a first version for Windows and Linux. Android comes later. No web app. Open source.

- Notes are plain `.md` files in a folder the user chooses. Other editors and agents may change them at any time.
- Notes never execute code. Extra blocks stay readable as text.
- Boards, tasks and recordings are separate objects that link to notes and back.
- Everything works offline. Cloud services are optional and chosen by the user.

## 2. Version 0.1 scope

Everything in this table belongs to 0.1. The milestone says when it is built.

| Area | What it does | Milestone |
|---|---|---|
| Notes | Open an existing folder, create, rename, move; autosave | M1, M2 |
| Editor | Live preview: markers hide and return on the cursor line; checkboxes, callouts, code | M2 |
| Smart lists and `/` menu | Return continues and renumbers lists; `/task`, `/table` and others insert Markdown | M2 |
| Profile | Name and picture, kept on the Mac; no account | M2 |
| Languages | English by default, Polish in Settings; `/` commands work in both | M2 |
| Frontmatter | YAML properties shown above the note, edited one by one, always as rows; standard names (`created`, `updated`, `tags`) and suggestions; a broken block is reported, never rewritten | M1, M2 |
| Tags and hashtags | `#tag`, `#parent/child` in text and `tags:` in frontmatter are one list | M1, M2 |
| Links and backlinks | `[[Note]]`, `[[Note#Heading\|text]]`, Markdown links; "Linked here" with the sentence; rename updates links | M1, M2 |
| Search | Ignores case, Polish diacritics and small typos; `#tag` filter | M1, M2 |
| Graph | Notes and links, whole or around one note; drawn with Core Graphics | M2 |
| Templates | Files in `templates/` with `{{title}}`, `{{date}}`, `{{time}}`; a folder can have its own, kept in the template as `template-for` | M1, M2 |
| Images and PDFs | Paste or drag; copied to `attachments/`; image and first PDF page shown in the note | M1, M2 |
| Version history | Automatic versions, comparison, restore | M1, M2 |
| Trash | Delete with recovery; permanent delete only on request | M1, M2 |
| Conflicts | Three-way merge; a screen for lines changed on both sides | M1, M3 |
| Git sync | Optional sync method through the user's own repository | M1, M3 |
| Terminal and agents | Detects Claude Code, Codex, Gemini CLI; opens them in the note folder; shows and reverts their changes | M3 |
| Command palette | ⌘K for notes and actions | M2 |
| Appearance | Light and dark, glass level and transparency | M2 |
| Boards | Columns, cards, card and note side by side; each board chooses what its cards show | M4 |
| Today and tasks | Dated cards, dated checkboxes, quick tasks; a day or a week; repeating tasks | M4 |
| Calendar | Day, week and month with tasks and events; meeting notes. Events are only read | M4 |
| Reminders | "jutro 15:00" becomes a local notification | M4 |
| Quick capture | Global shortcut on Mac; share sheet and widget on iPhone | M4, M5 |
| iPhone app | Today, calendar, notes, boards, graph, writing, pictures, recording, share menu, widgets, Live Activity. Built; the last five need a check on a real iPhone | M5 |
| iCloud | Sync through iCloud Drive | M5 |
| Recording | Choice of microphone and output; local or own-key transcription; speakers from the two sides of a call, or from services that tell them apart; optional summary with points, decisions and next steps | M6 |
| First run | New folder, existing folder, empty states | M2, M5 |

**0.2, released for the Mac on 2026-12-30:** MCP server for agents, Siri and Shortcuts, meeting notes prepared from the last meeting, click a time to hear it, local models through Ollama, similar notes, text search in images, Apple Notes import, files in folders, export to PDF and Markdown, encrypted sync (experimental), the first Windows and Linux app.
**0.3, being built:** tables drawn as tables, pinned notes, number of words, words such as `@tomorrow` on cards, more services and models
for speech and summaries. Chosen on 2026-12-31 and not built yet: outline and folding, several notes at once, two notes side by side,
saved searches, links that open Noter (`noter://`), notes in Spotlight, backup, saving web pages, LaTeX, Mermaid, tasks from a meeting on a
board, time a task takes, writing events, dictation, noticing a call, a lock with Touch ID, updates from inside the app.
**Next:** a check on a real iPhone, a trial on Windows and Linux with a signing certificate, an outside review of encrypted sync.
**Later:** Android; recording, calendar, graph and terminal on Windows and Linux.
**Not planned:** plugin marketplace, database tables, handwriting on iPad, shared folders, publishing notes, accounts of Google in the app, chat as the home screen, answers about notes inside the app (an agent in the terminal does that).

## 3. Architecture

```text
SwiftUI views (macOS, iPhone)
        |
  AppModel: screen state, autosave timing, file watching
        |
  UniFFI bindings
        |
  noter-core (Rust): Noter facade = use cases
        |
  vault   parse   index   history   trash   merge   git   templates   sync
```

- Rules live in the Rust core once. Swift owns presentation, system permissions and timing.
- The facade is the only entry point. Modules below it do not call each other's storage.
- `core/protocol` and `core/server` are the wire format and the server for encrypted sync.
- Extensions of the iPhone app never open the notes folder. They leave an item in the App Group, and the app files it through the core.
- Provider boundaries (transcription, calendar, encrypted sync) get a small contract when they are built, not before.

| Layer | Choice |
|---|---|
| Core | Rust, UniFFI |
| Index | SQLite FTS5: a cache that can be deleted and rebuilt |
| macOS and iPhone | SwiftUI; AppKit/UIKit text view for the editor |
| Editor layout | TextKit 1: its glyph API hides markers without changing the text. TextKit 2 has reported stutter in long documents |
| Terminal | SwiftTerm |
| Calendar, reminders | EventKit, local notifications |
| Local transcription | FluidAudio with Parakeet (Ultra recommended, v3, Redux, v2) and Cohere Transcribe 2 Nano, each pinned to a checked revision; without its speaker model: that one has an unclear licence |
| Services for speech and language | Swift AI SDK, only its providers, behind `Transcriber` and `LanguageModel`; one own `fetch` for retries and errors. Most return text only, so Noter cuts the recording at pauses to get times. ElevenLabs, OpenAI-style speech and Ollama are asked directly |
| Windows, Linux | Tauri 2, Preact and CodeMirror 6 on the same core |

## 4. Files

```text
My notes/
  Projects/Plan.md        notes, any folder structure
  attachments/            pasted images and PDFs
  templates/              note templates
  .noter/trash/           deleted files with their original path
```

- **Outside the folder** (Application Support, one directory per vault): `index.db`, a cache, and `history.db`, the version history. SQLite files must not sit inside a synced folder. History is therefore per device in 0.1.
- **Boards:** Markdown compatible with the Obsidian Kanban plugin: `##` columns and `- [ ]` cards.
- **Task dates:** the format of the Obsidian Tasks and Planner plugins: `📅 2026-12-30`, `🕒 15:00`, `🔁 every weekday`.
- **Checkboxes** without a date stay in their note and never reach Today.

## 5. Rules that protect data

1. A save compares three texts: what the editor loaded, what the user wrote, what is on disk now. Equal disk text is overwritten; independent edits are merged; overlapping edits become a conflict and nothing is written.
2. Files are written to a temporary file in the same folder, flushed, then renamed over the original.
3. The previous text enters history before it is replaced. Autosaves within five minutes share one version; restore, merge, sync and external changes always get their own.
4. Paths are relative to the vault. Absolute paths, `..` and links leading outside are refused.
5. Delete moves to the trash. Permanent deletion is a separate, confirmed action.
6. A file that is not UTF-8 is listed but not opened or changed.
7. An index failure never blocks reading or saving a note.

## 6. Sync

One method per vault: none, iCloud, Git, or encrypted sync (0.2).

**Git (Mac)**
- Uses the installed `git` and the user's own credentials. Noter stores no passwords or tokens.
- One sync: commit local changes, fetch, merge, push. Never force-push, rebase or reset.
- Repository hooks are not run, because opening a folder must not execute its code.
- Conflicts open in the same screen as other conflicts. The merge finishes when every file is resolved, and can be aborted.
- `.noter/` is excluded through `.git/info/exclude`, so the user's `.gitignore` stays untouched.
- Hidden on iPhone: iOS has no `git` program, so it needs a Git library and separate credential storage; not in 0.1.

**iCloud**
- The user opens a folder in iCloud Drive, on the Mac and through the document picker on iPhone (security-scoped bookmark). No iCloud container of the app: the notes stay in a folder the user chose, and nothing depends on the developer account.
- Reads and writes are coordinated on iPhone, and on the Mac when the folder is in iCloud Drive.
- A file that is not downloaded is listed and requested, never treated as deleted or empty.
- Versions of a note changed on two devices end in a merge or on the conflict screen. iCloud does not tell their common origin, so only lines one side has more are merged.
- Index and history stay on each device.
- Without Advanced Data Protection Apple holds the keys, so the app must not call it end-to-end encrypted.

**Encrypted sync:** encrypted snapshots, merged on the device; the server stores ciphertext and is run by the user. The design is in [Encrypted sync](encrypted-sync.md). It is experimental and off by default, and it is not advertised before an external review. Open: the review, keys that are safe from quantum computers, a screen on Windows and Linux.

## 7. Terminal and agents (Mac)

- Tools are found through the user's login shell, because apps started from Finder get a shorter `PATH`.
- Logos identify the tools and belong to their owners; the icon files come from `@lobehub/icons-static-svg` (MIT).
- The folder is a starting point, not a security boundary. The screen says so.
- Before a tool starts, Noter saves a version of every note. Later changes appear in the note with undo.
- The MCP server is a separate program in the app. It keeps its own index, because the app finds outside changes by comparing files with its index. No deleting, renaming or files other than notes.
- Child processes inherit the App Sandbox and developers report job-control failures there, so 0.1 is a notarized direct download, not a Mac App Store app.

## 8. Design

- Minimal, elegant, functional. Neutral greys; one blue accent for dates, links and the caret; red only for recording and current time. System font.
- Three columns; card, transcript, history or terminal opens beside the note.
- Buttons float in groups. Glass levels: off, sidebar, sidebar and buttons (default), whole window, plus transparency. Note text stays on an opaque background except at the last level.
- System glass on macOS 26 and later, older system blur before it. Reduce Transparency turns it off.
- Rejected: serif single column (B), colour-coded notebooks (D), paper sheets (E), teal and peach timeline (F).

**Motion.** It shows where something went or confirms an action, never delays typing, can be interrupted, and becomes a short fade with Reduce Motion. Start at 120 ms for feedback and 200-280 ms for panels.

| Moment | Motion |
|---|---|
| Completing a task | Tick draws, text dims, row leaves after a pause |
| Floating buttons | Groups merge on scroll down, separate on scroll up |
| Card to note | Card grows into the side panel and returns |
| Dragging a card | Lifts, neighbours make room, settles |
| Date recognised | Text turns blue, bell appears |
| Recording | Button opens into the bar; waveform follows the real level |
| Change from outside | Tint on the lines an agent or another device wrote, fading after about two seconds |

No motion for typing, the caret, switching notes or search results.

## 9. Milestones

Each milestone ends with a usable build. "Done" is checked, not assumed.

| | Contents | Done when |
|---|---|---|
| **M1 Core** | Vault, parsing, index, backlinks, tags, search, templates, attachments, history, trash, merge, Git | Tests cover the rules in section 5, including two writers and a real Git remote |
| **M2 Mac notes** | Three columns, editor, properties, backlinks, tags, templates, attachments, history, trash, ⌘K, appearance | It works on a copy of a real vault; typing in a 10,000-line note stays within the threshold below |
| **M3 Agents and Git** | Terminal, detection, agent changes, Git sync, conflict screen | A change by Claude Code can be reviewed and undone; a Git conflict is resolved in the app |
| **M4 Boards and Today** | Boards, tasks, calendar, reminders, quick capture | A dated checkbox, card and event appear in Today; a reminder fires |
| **M5 iPhone and iCloud** | iPhone app, iCloud, share sheet, widget | The same note edited offline on both devices merges or shows a conflict |
| **M6 Recording** | Microphone, Mac audio, transcription, summary | A Polish call is transcribed offline; silent system audio is detected |
| **Release 0.1** | Icon, name, licence, notarization, documentation | A clean Mac can install and open a folder |

**Editor threshold (proposed):** on a 10,000-line note, handling one typed character takes under 8 ms at the 95th percentile, and opening it takes under 300 ms. Return at the top of a long numbered list renumbers the rest and may take one frame at 60 Hz (16 ms). Measure on the real Mac and iPhone.

## 10. Risks

| Risk | Response |
|---|---|
| Editor is not fluid in long notes | Measure in M2 before adding features; restyle only edited lines |
| Two writers change one file between check and rename | Window is short, not zero; history keeps the replaced text that was read. In iCloud Drive and on iPhone file coordination closes it for apps that take part |
| iCloud is slow or a file never downloads | The note shows that it waits; nothing blocks, and the folder is read again every few seconds |
| iPhone cannot record calls or other apps | Say so in the app; microphone only |
| Mac audio returns silence without permission | Detect silent input and tell the user |
| Recording other people | Remind the user to tell them |
| Tolaria is AGPL-3.0 | Do not copy its code; Quiet is MIT |

## 11. Open questions

- Name. The licence is Apache-2.0.
- Whether action items should also go to a board; now they are tasks in the note.
- Whether history should sync between devices after 0.1.

## 12. Sources

- Glass and motion: https://developer.apple.com/design/human-interface-guidelines/materials, https://developer.apple.com/design/human-interface-guidelines/motion
- Sandbox: https://developer.apple.com/forums/thread/706390, https://developer.apple.com/forums/thread/865971
- TextKit 2: https://developer.apple.com/forums/thread/729491; background recording: https://developer.apple.com/forums/thread/770556
- https://github.com/s1dashu/quiet-md, https://github.com/refactoringhq/tolaria, https://github.com/mozilla/uniffi-rs
- https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3, https://github.com/FluidInference/FluidAudio, https://github.com/insidegui/AudioCap
