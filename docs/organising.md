# Organise and find

## Folders

Folders in the sidebar are folders on disk. Move a note from its **More** menu; links to it are updated.

## Tags

Write `#work` or `#work/plan` in the text, or `tags:` in the properties. Both end up in one list in the sidebar.

## Links

Type `[[` to link to a note. `[[Note#Heading]]` leads to a heading and `[[Note|text]]` shows other text.
Under each note, **Linked from** lists the notes that link to it, with the sentence around the link.
Renaming a note updates the links to it.

## Search

⌘K searches titles and text. It ignores letter case, accents and small typos. Add `#tag` to search within a tag.
The same window runs commands, such as opening a terminal.

## Templates

Every note in `templates/` is a template. `{{title}}`, `{{date}}` and `{{time}}` are filled in when you use it from
**File → New from Template** or ⌘K.

## Properties

YAML between `---` lines at the top of a file is shown above the note and can be edited there. If it cannot be read,
Noter says so and leaves it as it is.
