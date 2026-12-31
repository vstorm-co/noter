# Today and tasks

**Today** gathers every open checkbox that has a date, from all notes: overdue, due today and due in the next 7 days.
Tasks with a time come first. A checkbox without a date stays in its note.

A task is one line of Markdown, in the format of the Obsidian Tasks and Planner plugins:

```markdown
- [ ] Send offer 📅 2026-12-30 🕒 15:00
- [ ] Weekly report 🔁 every friday 📅 2027-01-01
- [x] Call Ola 📅 2026-12-29 ✅ 2026-12-29
```

## A day or a week

**Day** shows what is late, the tasks and events of the day, and the next 7 days. **Week** shows the seven days one below
another.

- The arrows, ⌘← and ⌘→, or a swipe with two fingers go to the earlier or later day or week. **Today** and ⌘T come back.
- In a week, drag a task to another day to move it there. Click the name of a day to see only that day.
- A task added without a date goes to the day on the screen.

The hours of a day are in the [calendar](calendar.md).

## Work with tasks

- **Click the circle** to complete a task. Noter adds `✅` and the date. The row leaves after a moment; click it again or
  use **Undo** to bring the task back.
- **Right-click** a task to move it to today, tomorrow, next Monday or another date.
- **Click the text** to open the note at that line.

Noter changes only the line of the task. If that line changed in the meantime, nothing is edited and Noter tells you.

## Add a task

Type in the field at the top, for example `Send offer tomorrow 15:00` or `Wyślij ofertę jutro o 15:00`. Below the field
you see the date and time Noter understood. Return adds the task to the end of `Tasks.md` in your notes folder.

| Write | Meaning |
|---|---|
| `today`, `tomorrow`, `dziś`, `jutro`, also with `@` | that day |
| `friday`, `on Friday`, `piątek`, `w piątek`, `do piątku` | the next Friday, never today |
| `2026-12-30` | that date |
| `15:00`, `at 9:30`, `o 9:30` | the time |

These words work in both languages at any time. Without a date the task is for today. Phrases such as "next friday" are
not guessed: they stay in the text.

## Repeating tasks

When you complete a task with `🔁` in Today, Noter writes the next one in the line above and marks the old one as done.
The next date counts from the due date, or from today when the rule ends with `when done`.

| Rule | Examples |
|---|---|
| days, weeks, months, years | `every day`, `every 2 weeks`, `every month`, `every 3 years` |
| working days | `every weekday` |
| days of the week | `every monday`, `every week on Tuesday, Friday`, `every 2 weeks on Monday` |

A task with any other rule is left as it is, with a message. A checkbox clicked inside a note is only marked as done:
the next occurrence is written from Today.

## Reminders

Turn on **Remind me about tasks with a time** in the `…` menu of Today. macOS then asks for permission to show
notifications. If you refused it, allow Noter in **System Settings › Notifications**.

A bell next to a date shows that Noter will remind you of it.

Reminders work when Noter is closed, for the 64 nearest tasks. Changes made by other programs count from the next time
Noter is open.

## Capture from any app

Press ⌃⌥N in any app, write and press Return.

- A date or an hour makes the text a task: "Send offer tomorrow 15:00".
- Without one it becomes a note. The first line is its name; ⇧Return starts a new line.
- **Note** and **Task** below the text override that choice.
- Escape closes the window. The text waits there until you save it.

With capture on, Noter stays in the menu bar after its window is closed. Its icon also lists what is due today. Change the
keys or turn capture off in Settings › General.
