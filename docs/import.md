# Import from Apple Notes

Settings › General › **Import notes** › **Choose folders…**. macOS asks whether Noter may control Notes; that is the only way for
an app to read them. Noter reads and changes nothing there. Then choose the folders and press **Import**.

| In Apple Notes | In Noter |
|---|---|
| Folders | the same folders inside `Apple Notes` |
| Headings, bold, italics, lists, links, tables | Markdown |
| Pictures and other files | files in `attachments/`, shown in the note |
| Dates of creation and change | `created`, `updated` and the date of the file |

- **Checklists become plain lists.** Apple does not tell other apps which items are done.
- **Locked notes stay in Apple Notes.** Unlock them there first to copy them. Noter counts them.
- **Drawings** are copied only when Apple gives them as a picture.
- **Recently Deleted** is left out unless you turn it on.

You can stop at any time: what is copied stays. Importing again adds only notes that are not here yet, because each copy keeps
its origin in the property `imported-from`. A note you changed in Noter is never replaced. Changes made later in Apple Notes
are not copied.

If you refused the permission, allow it in **System Settings › Privacy & Security › Automation**.
