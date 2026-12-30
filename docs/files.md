# Files and formats

```text
My notes/
  Projects/Plan.md     notes, in any folders
  attachments/         pictures and PDFs you add, recordings
  templates/           note templates
  .noter/trash/        deleted notes
```

| In the file | Meaning |
|---|---|
| `- [ ] text` | task |
| `📅 2026-12-30 🕒 15:00` | due date and time |
| `kanban-plugin: board` in the properties | the file is a [board](boards.md) |
| `#tag`, `#parent/child` | tag |
| `[[Note]]`, `[[Note#Heading|text]]` | link to a note |
| `> [!note]` | callout |
| `---` at the top | properties in YAML |

Two databases live outside the folder, in `~/Library/Application Support/Noter`: a search index, which Noter rebuilds
when needed, and the version history. They are not in your notes folder because syncing would damage them.
A [recording](recording.md) stays there too until it ends, and the speech model is in `Models`.
