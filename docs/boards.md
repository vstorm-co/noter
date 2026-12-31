# Boards

A board has columns with cards. Boards have their own section in the sidebar and do not appear among notes.
Checkboxes written in notes never appear on a board.

Click **+** next to **Boards** and give the board a name. It starts with three columns. Cards moved to the last one are
marked as done.

## Cards

- **Add:** click **Add card** and write. Return adds the card and waits for the next one, Escape stops.
- **Edit:** double-click the card. Return saves, Option-Return starts a new line, Escape leaves the card as it was.
- **Dates:** write `@tomorrow` or [another word for a day](writing.md#tasks-and-dates), and it becomes the due date.
- **Move:** drag it, also to another column. Hold it at an edge to scroll.
- **Everything else:** right-click the card to mark it as done, move it, delete it or link a note.

The magnifying glass dims the cards that do not have the words you type.

⌘Z takes back the last change of the board. Changes made to the file elsewhere in the meantime stay.

From the keyboard, on a selected card:

| Key | Action |
|---|---|
| Arrows | select another card |
| ⌘ and an arrow | move the card |
| Return | edit |
| Space | mark as done or not done |
| Delete | delete |

## What cards show

The sliders button at the top of the board chooses what is on the cards: the checkbox, description, date, priority, tags and
checklist progress. A card with a link to a note can also show the beginning of that note and any of its properties, such as
`status`. The name of the card is always there.

The choice belongs to the board and is saved in its file as `card-fields`, so it is synced with it. The width of columns
is a setting of this Mac, wide at first.

## Columns

Drag a column by its header, double-click the name to change it, or use the **…** menu. Deleting a column with cards asks
first, because its cards go with it.

## Notes and cards

Write `[[Note]]` in a card, or choose **Link a note…** or **Create a note from the card** in its menu. The note opens next to
the board. Under the note, **Linked from** shows the boards that mention it.

A date is written as in [tasks](files.md): `📅 2026-12-30 🕒 15:00`. The card shows it as a word, such as "tomorrow".

## The file

A board is a Markdown file in the format of the Obsidian Kanban plugin, so it opens in both apps:

```markdown
---

kanban-plugin: board

---

## To do

- [ ] Call [[Ola]] 📅 2026-12-30

## Done

**Complete**
- [x] Send the plan
```

Noter changes only the lines of the card or column you change. The plugin's settings, its archive and any other text stay
as they are, but Noter does not show them. A number in a column name, such as `Doing (3)`, is the plugin's card limit; Noter
shows it as part of the name.

If the same place was changed in two apps at once, Noter asks what to keep, as it does for [notes](safety.md).
