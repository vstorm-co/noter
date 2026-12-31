# Settings

Open **Settings** at the bottom of the sidebar, or press ⌘,. It is a page of the main window, so you see each change at once.
Press Esc to go back to where you were.

## General

- **Language:** English or Polish. English is the default whatever language the system uses. System menus follow after you
  open Noter again.
- **Notes folder:** the folder Noter has open. **Change…** opens another one; the files stay where they are.

### New notes

- **Standard properties:** new notes get `created`, `updated` and `tags`. See [Properties](organising.md#properties).
- Folders with their own [template](organising.md#templates) are listed here.

### Import notes

Copies notes from Apple Notes. See [Import from Apple Notes](import.md).

### Profile

There is no account. Your name and picture only show who uses Noter on this Mac.

- **Name:** without one, Noter uses your name from the system.
- **Picture:** choose a file or drop one on the circle. Noter keeps a small square copy without the place and camera
  data of the photo. Without a picture you see your initials.

The picture is saved as `~/Library/Application Support/Noter/profile.png`, never in your notes folder, so it is not synced.
Click your picture at the bottom of the sidebar to open the settings.

## Appearance

- **Theme:** same as the system, light or dark.
- **Glass:** off, the sidebar, the sidebar and buttons, or the whole window. The small pictures show the difference. Note
  text stays on a solid background except with the whole window.
- **Transparency:** how much of what is behind shows through. Some colour always stays, so that text can be read.

Glass is Liquid Glass on macOS 26 and later, and the older system blur before it. If **Reduce transparency** is on in the
system settings, glass is off.

## Sidebar

- **Show in the sidebar:** turn Boards, Folders, Tags, the Graph and the Calendar on or off. Hidden sections stay in your notes and in search.
- **Counts:** the number of notes and tasks next to each name.

Click the name of a section in the sidebar to fold it. Noter remembers it. ⌃⌘S, or the button in its corner, hides the
whole sidebar.

## Editor

The piece of a note at the top shows each change at once.

- **Font:** the one of the system, serif, rounded or monospaced. Code is always monospaced.
- **Text size:** from 12 to 24 points. Checkboxes and pictures in the text grow with it; the title of the note does not.
- **Headings**, **Line spacing**, **Space between paragraphs:** each in three steps.
- **Line width:** narrow, normal, wide or widest.
- **Always show Markdown signs:** also outside the paragraph with the cursor.
- **Words into dates:** see [Writing](writing.md). Turn it off to keep `@tomorrow` as you typed it.
- **Spelling, grammar, replacements, smart quotes and dashes:** done by macOS. What would change the text while you type is off
  at first, and never touches code.
- **Text cursor:** thin, regular or thick; blue, the color of the text, or gray; blinking or steady. The cursor has the same height in every line, empty or not, and is taller only in
  headings. If the system is set to a cursor that does not blink, it stays steady in Noter too.
- **Similar notes:** the list below a note, see [Links](organising.md#links).
- **Standard look:** puts the font, sizes and spacing back.

## Calendar

Accounts of Google, Apple, Microsoft and others, and which calendars are shown. See [Calendar](calendar.md#events-from-your-mac).

## Recording

- **Input:** the microphone.
- **Record the sound of the Mac:** the other people in a call. Without it only your microphone is recorded.
- **Output:** everything the Mac plays, or only what goes to one device.

See [Recording](recording.md#choose-the-microphone-and-the-sound).

## AI

- **Transcription:** the service, with its key or a model on this Mac, and whether it starts when a recording ends.
- **Language model:** the service that writes summaries, its key and the model. See [AI](ai.md).
- **Summaries:** on or off, their length and your instructions. Off at first.
- **AI agents:** commands that let Claude Code, Codex and others use your notes. See [Terminal and agents](agents.md).

## Sync

The Git repository for your notes. See [Sync with Git](git-sync.md).
