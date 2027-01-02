# Organise and find

## Folders

Folders in the sidebar are folders on disk. Move a note from its **More** menu; links to it are updated.

## Pinned notes

Right-click a note and choose **Pin to top** to keep it first in lists; on iPhone, swipe it to the right. Noter writes
`pinned: true` in the properties of the note, so it is pinned on every device.

## Several notes at once

On the Mac, hold ⌘ and click notes in the list, or hold ⇧ to take all notes up to the one you click. The bar below the list moves them,
gives them a tag or puts them in the Trash, and they can be dragged to a folder together. On iPhone, open **All Notes**, a folder or a
tag and tap **Choose**.

The message afterwards has **Undo**, which takes the whole action back. Links to moved notes are corrected both ways. A note that could
not be moved, for example because the folder already has one with its name, stays where it was, and the message names it.

## Tags

Write `#work` or `#work/plan` in the text, or `tags:` in the properties. Both end up in one list in the sidebar.

## Links

Type `[[` to link to a note. `[[Note#Heading]]` leads to a heading and `[[Note|text]]` shows other text.
Under each note, **Linked from** lists the notes that link to it, with the sentence around the link.
Renaming a note updates the links to it.

**Similar notes** below them are about the same things but not linked yet. The button next to one inserts a link at the cursor.
Noter compares rare words on this device, without a language model. Turn the list off in Settings › Editor.

### From other apps

**Copy link to note** in the menu of a note gives an address such as `noter://note/Work/Plan.md`. Paste it in a calendar, a task or a
mail, and it opens the note in Noter. The same address works on the Mac and on iPhone when both have the note.

Such a link only opens notes of the folder that is open in Noter; it cannot change or delete anything. It still works after you move the
note, as long as no other note has the same name. After you rename the note, copy the link again.

## Search

⌘K searches titles and text. It ignores letter case, accents and small typos. Add `#tag` to search within a tag.
The same window runs commands, such as opening a terminal.

Text in pictures counts too: a search for a word on a photo of a receipt finds the note with the photo. Noter reads
pictures in Polish and English on this device, a few moments after they are added. Handwriting is often read wrong.

To ask a whole question instead of looking for words, start an agent in the [terminal](agents.md).

## Graph

**Graph** in the sidebar, or ⌃⌘G, shows notes as points and links as lines. The more links a note has, the larger it is.
Boards are squares. A hollow circle is a note that a link names but nobody has written yet; click it to write it.

- Point at a note to see only what it is linked to. Click it to open it next to the graph.
- Drag to move around, pinch or turn the mouse wheel to zoom, double-click an empty place to see everything.
- Drag a note to pull it out of a crowd.
- The options add tags, or leave out notes without links and notes not written yet.

**Show connections** in the **…** menu of a note opens the graph around that note, up to three links away.

## Templates

Every note in `templates/` is a template. `{{title}}`, `{{date}}` and `{{time}}` are filled in when you use it from
**File → New from Template** or ⌘K.

A folder can have its own template. Right-click the folder in the sidebar and choose one under **Template for new notes**,
or make a new one there. Every new note in the folder then starts with it. A folder without a template uses the one of the
folder above it. Right-click **All Notes** to choose a template for everything else.

The choice is saved in the template, so it is synced with your notes:

```yaml
template-for: [Work, Work/Meetings]
```

## Properties

YAML between `---` lines at the top of a file is shown above the note as one line. Click it to edit the properties one by
one. ⌘; adds a property.

Noter suggests names and values you already use; Tab takes the first suggestion. If the properties cannot be read, Noter
says so and leaves them as they are.

These names are the standard ones:

| Name | Holds |
|---|---|
| `created` | the day the note was made |
| `updated` | the day of the last change |
| `tags` | a list of tags |
| `status`, `type`, `source`, `summary` | text of your choice |

- New notes get `created`, `updated` and `tags`. You can turn this off in [Settings](settings.md).
- `updated` follows your edits in every note that has it, at most once a day. Notes without it are left alone.
- Other spellings, such as `createdAt` or `modified`, work the same way. The menu of the property offers the standard name.
