# Write

Notes are Markdown. Markers such as `**` hide when the caret leaves the line and come back when it returns,
so the text stays readable and the file stays plain. Noter saves as you type.

## The `/` menu

Type `/` at the start of a word, then a few letters. Return inserts the selected item; Esc closes the menu.
Commands work in English and Polish, whatever language the app uses.

| Command | Polish | Inserts |
|---|---|---|
| `/task` | `/zadanie` | `- [ ]` checkbox |
| `/list` | `/lista` | `-` list |
| `/number` | `/numerowana` | `1.` list |
| `/h1`, `/h2`, `/h3` | `/nagłówek 1` … | heading |
| `/quote` | `/cytat` | `>` quote |
| `/note` | `/uwaga` | `> [!note]` callout |
| `/code` | `/kod` | code block |
| `/table` | `/tabela` | table |
| `/line` | `/linia` | dividing line |
| `/today`, `/tomorrow` | `/dziś`, `/jutro` | due date |
| `/link` | `/notatka` | link to a note |
| `/image` | `/zdjęcie` | picture or file |
| `/record` | `/nagraj` | [recording](recording.md) into this note |

## Lists

- **Return** starts the next item: a new checkbox, bullet or number.
- **Return** on an empty item ends the list.
- **Tab** and **Shift-Tab** change the level.
- **Shift-Return** starts a new line in the same item.
- Numbers below the caret are corrected when you add or remove an item.

## Tables

Insert a table with `/table`, or write one in Markdown. Its columns fit their text, and text too long for the page wraps inside
its cell. In such a wide table the row with the caret shows its Markdown while you edit it.

- **Tab** and **Shift-Tab** move between cells. Tab in the last cell adds a row.
- **Return** adds a row below. In an empty last row it leaves the table.
- Right-click a cell and choose **Table** to add or delete rows and columns or to align a column. On iPhone, touch the text and
  choose **Table** from the menu.

In the file a table stays plain Markdown. Tables longer than 400 rows are shown as text, so that writing stays fast.

## Tasks and dates

Click a checkbox to complete a task. Add a due date with `/today`, or write it as `📅 2026-12-30`, with an optional
`🕒 15:00`. The note shows it as "today 15:00" or "Friday". Dated tasks from all notes appear in
[Today](today.md).

Write `@tomorrow` and a space, and it becomes the date: a due date in a task, and the plain date in other text. Undo brings
the word back. The words work in both languages:

| Write | Date |
|---|---|
| `@today`, `@dziś` | today |
| `@tomorrow`, `@jutro` | tomorrow |
| `@pojutrze` | the day after tomorrow |
| `@yesterday`, `@wczoraj` | yesterday |
| `@friday`, `@piątek` and the other days | the next such day, never today |

## Pictures and PDFs

Paste a picture or drag a file into the note. Noter copies it to `attachments/` and shows the picture or the first page.

## Length

Below each note Noter shows the number of words and the time of reading. On iPhone they are in the **More** menu.

## Shortcuts

| Keys | Action |
|---|---|
| ⌘N | New note |
| ⌘O | Open another folder |
| ⌘K | Search notes and commands |
| ⌘S | Save now |
| ⌘B, ⌘I | Bold, italic |
| ⌘L | Checkbox |
| ⇧⌘H | Version history |
| ⇧⌘T | Terminal |
| ⇧⌘S | Sync with Git |
