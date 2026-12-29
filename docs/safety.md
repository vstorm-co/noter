# History, trash and conflicts

## Version history

⇧⌘H shows earlier versions of a note and what changed since each one. **Restore** brings a version back and keeps the
current text as a version too. Changes saved within five minutes share one version. Restores, merges and changes from
other programs always get their own.

The history is kept on this Mac, outside your notes folder. It is not synced.

## Trash

Deleting moves a note to the trash inside your notes folder (`.noter/trash`). It stays there until you delete it forever.

## Changes from other programs

Noter notices when another program changes a file. If you were editing the same note:

- changes in different places are merged,
- changes in the same place become a conflict. Nothing is overwritten; you choose what stays.

## What Noter never does

- It never runs code from a note.
- It never opens or changes files outside your notes folder through a link.
- It never changes a file that is not valid UTF-8 text.
