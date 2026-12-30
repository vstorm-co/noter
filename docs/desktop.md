# Windows and Linux

There is a first version of Noter for Windows and Linux. It uses the same core as the Mac app, so files, links, search, history and
merging work the same way, and one folder can be used from several computers.

There is no download yet. You can [build it](develop/building.md#windows-and-linux), or take an unsigned installer from the
`desktop` jobs of a CI run on GitHub. **It has been tried on a Mac and by automatic tests, not yet by people on Windows or Linux.** Keep
a copy of your notes.

## What works

- **Notes:** choose or create a folder, write, rename with links, move, delete to the Trash. Notes save by themselves; a change from
  another program is merged, or shown as a conflict
- **Editor:** markers hide except in the line you write in; lists, tasks, callouts, code, pictures, links, and the `/` menu in English and Polish
- **Find:** `Ctrl+K` for notes and commands, search in the text, tags, backlinks
- **Properties, version history and the Trash**
- **Today and boards:** type `Send offer tomorrow 15:00`, complete, move, drag cards and columns
- **Quick capture:** `Alt+Shift+N` in any app; you can change the keys in Settings
- **Settings:** language, light and dark, text size, line width, parts of the sidebar

## Shortcuts

| Keys | Action |
|---|---|
| `Ctrl+K` | find a note or a command |
| `Ctrl+N` | new note |
| `Ctrl+B`, `Ctrl+I` | bold, italic |
| `Ctrl+L` | make a line a task, or complete it |
| `Ctrl+\` | show or hide the sidebar |
| `Ctrl+,` | settings |
| `Ctrl+arrow` on a card | move the card |

## What is only on the Mac

Recording and transcripts, the calendar, the terminal and agents, the graph, the Git screen, reminders, and previews of PDFs: a PDF opens
in its own app. Recording with sound and the calendar need other system parts on each platform and come later. If your folder
is a Git repository, Noter leaves it alone; sync it with Git yourself.

## Differences between systems

- **Windows:** needs Windows 10 or 11. The sidebar uses the Mica material on Windows 11. The installer gets the WebView2 runtime when it is missing.
- **Windows, unsigned:** SmartScreen warns about an unknown publisher until the app is [signed](develop/releasing.md#windows).
- **Linux:** needs WebKitGTK 4.1, as in Ubuntu 22.04 or later. The AppImage carries it with it.
- **Linux, closing:** the window closes the app, because not every desktop shows icons of apps in the background.
- **Linux, Wayland:** apps cannot register a global shortcut in the way Noter does. Quick capture works on X11; on Wayland the shortcut does not
  react in other apps.

## Privacy

The app loads nothing from the internet. Pictures on web addresses are not shown, and HTML and scripts in a note stay text. A click on a link opens
web and mail addresses in your browser; other addresses are refused.

## Where the data is

| | Settings | Search index and version history |
|---|---|---|
| Windows | `%APPDATA%\co.vstorm.noter.desktop` | `%LOCALAPPDATA%\co.vstorm.noter.desktop` |
| Linux | `~/.config/co.vstorm.noter.desktop` | `~/.local/share/co.vstorm.noter.desktop` |

Notes stay in your folder. Deleting the second folder deletes the version history.
