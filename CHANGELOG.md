# Changelog

## Unreleased

- iPhone: a new first screen. Keep notes in iCloud Drive with one tap, only on this iPhone, or in a folder you have; a first note shows the basics
- Outline: a list of the headings of a note, which shows where you are. Sections fold behind their heading, and the file stays as it is
- Choose several notes in a list with ⌘ or ⇧, or with **Choose** on iPhone, to move, tag or delete them together
- **Undo** in the message after moving, tagging or deleting notes
- Links that open a note from other apps: **Copy link to note** gives a `noter://` address
- Fixed: on Windows and Linux, a name written right after a note opened could be lost
- Fixed: on a slow iPhone, a new note could open without the keyboard
- Tables look like tables. Columns fit their text and long text wraps; Tab moves to the next cell, Return adds a row, and the
  menu of the right mouse button adds, deletes and aligns rows and columns. The file stays plain Markdown
- Pin a note to keep it first in lists. It is kept as `pinned: true` in the note, so it is pinned on every device
- The number of words and the time of reading below each note
- `@tomorrow` and similar words become dates on cards of a board too
- Fixed: after opening or closing a panel, the title of the note could take the keyboard, so typing renamed the note
- Fixed: version history stayed open beside files and screens that have no versions
- Write `@tomorrow`, `@jutro`, `@friday` or `@piątek` in a note and it becomes the date; in a task it becomes the due date
- The language is chosen from a menu on the first screen too, and on Windows and Linux
- Columns of a board are wide by default. A width you chose stays
- Removed **Ask your notes**. Start Claude Code, Codex or another agent in the terminal to ask about notes
- Clearer icons for the three headings in the `/` menu
- Choose the microphone, and whether everything the Mac plays is recorded or only one device
- Transcription with Deepgram, AssemblyAI, Google Gemini, Mistral, Groq, xAI, Gladia, Together AI, DeepInfra or your own server
- Five speech models for this Mac and iPhone, compared by accuracy, languages and size
- Summaries by Anthropic, Google Gemini, OpenRouter, Mistral, Groq, xAI, DeepSeek and others, LM Studio or your own server; pick any model
  of the service from a list that can be searched
- Models of Ollama can be downloaded in Noter, which shows the best one for your Mac
- Better summaries: main points by subject, decisions, open questions, and tasks with a person and a due date. Three lengths, your own
  instructions, and no limit on the length of a recording
- Settings › Calendar connects Google, iCloud, Microsoft and other accounts through macOS, and new events show without a restart
- Settings › AI holds transcription, models and summaries together
- More settings for the editor: font, size of headings, spacing of lines and paragraphs, a wider column, Markdown signs that always show,
  spelling, grammar, smart quotes and dashes

## 0.2.0 (2026-12-30)

- Calendar with a day, a week and a month: tasks with a date and events from the calendars of the Mac; add a task by
  double-clicking an hour, drag it to another day, create a note for a meeting
- Today shows the events of the day
- Quick capture: ⌃⌥N in any app opens a small window for a note or a task, and Noter stays in the menu bar
- Recording: the microphone and the sound of the Mac go into the note of a meeting, with a warning when nothing is heard and
  recovery after a crash
- Transcripts with times and speakers, on this Mac (Parakeet v3) or with your own OpenAI or ElevenLabs key; optional summary
  and next steps
- Recording with the microphone of the iPhone, also with a locked screen; it waits during a phone call and goes on after it
- Photos, the camera, files and copied pictures go into a note on the iPhone
- The `/` menu on the iPhone, also behind a button above the keyboard
- Calendar on the iPhone with a day, a week and a month
- Graph on the iPhone, for all notes or around one
- Cards can be dragged within a column and to another one on the iPhone
- Save texts, links and pictures from the share menu of other iPhone apps
- Widgets for the iPhone: today's tasks, which can be completed there, and buttons for a new task or note
- A recording shows on the locked screen and in the Dynamic Island of the iPhone, with pause and stop
- Listen in Noter: click a time in a transcript to hear it, with the spoken paragraph marked, on the Mac and the iPhone
- A note for a meeting that comes back links to the last one and lists what is still open
- Lines that an agent or another device writes into the open note are tinted for a moment
- Actions for the Shortcuts app, Spotlight and Siri: add a task, create, open and read notes, add to a note, today's tasks
- App icon
- An MCP server lets Claude Code, Codex, Gemini CLI and other agents search, read and add to your notes
- A first screen that makes a new folder with a short note, or opens one you have
- The sidebar can be hidden with ⌃⌘S
- Times and priorities of tasks are quiet labels in the text instead of coloured symbols
- Buttons above a note join while you scroll down
- iPhone app, built from source for now: Today, notes, boards, the same live-preview editor, properties, version history, trash,
  reminders and calendars, in English and Polish
- Today shows a day or a week, and you can go to earlier and later ones; drag a task to another day, or to an hour in the calendar
- Files in folders next to notes, with a preview; drop them on a folder, on a list or into a note
- Export a note to PDF or Markdown, alone or with its files, and print it
- Colours for code in Swift, Python, JavaScript, TypeScript, Rust, Go, SQL, shell and other languages
- Version history on a line of time, with what changed shown in place
- Buttons and rows answer to a press; panes give way to the note in a narrow window
- Properties above a note are always shown as rows
- Fixed: buttons at the top of the window and `…` menus that did not take every click, and a frame around the capture window
- Ask your notes: an answer with the notes it comes from, written by OpenAI with your key or by Ollama on this Mac
- Summaries of recordings by a model on this Mac, through Ollama
- Similar notes below a note
- Search finds text in pictures
- Import from Apple Notes with folders, dates, pictures and files
- A card grows into its note beside the board; a bell shows which dates have a reminder
- First version for Windows and Linux, built from source for now: notes, live-preview editor, search, properties, version history,
  trash, Today, boards and quick capture, in English and Polish
- Notes in iCloud Drive: notes that are not downloaded yet are shown and fetched, and a note changed on two devices is merged or
  shown as a conflict
- End-to-end encrypted sync through a server you run yourself, on the Mac and the iPhone: recovery words, devices added with a code. Experimental and
  not reviewed by anyone outside the project

## 0.1.0 (2026-12-30)

- Mac app: folders of Markdown notes, live-preview editor, smart lists, `/` menu, properties, tags, links and backlinks,
  templates, pictures and PDFs, search, version history, trash
- Boards: columns and cards in Markdown compatible with the Obsidian Kanban plugin, with dragging, keyboard control, undo
  and notes opening beside the board
- Boards: choose what cards show, also from the linked note; find cards; column width
- Graph of notes and links, for all notes or around one
- Standard properties `created`, `updated` and `tags`, an editor for each property and suggestions of names and values
- Templates for folders
- Today: complete, repeat, move and undo tasks, add one by typing "Send offer tomorrow 15:00" in English or Polish, and get
  reminders for tasks with a time
- Liquid Glass sidebar and buttons
- A settings page inside the app for language, appearance, the sidebar, text size, line width and text cursor
- Sidebar sections that can be folded or hidden
- A local profile with a name and picture
- Git sync with a screen for conflicts
- Terminal with Claude Code, Codex and Gemini CLI, and review of their changes
- English and Polish
