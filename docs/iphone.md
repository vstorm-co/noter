# iPhone and iCloud

The iPhone app opens the same folders as the Mac app. It needs iOS 18 and is not in the App Store yet: you can
[build it yourself](develop/building.md#iphone).

## Choose the folder

- **In iCloud Drive** keeps the notes in iCloud Drive, in the folder **Noter**. To use them on a Mac, open that folder in Noter there.
- **On this iPhone** makes a folder that stays on the phone, with a short note that shows the basics. It is in the Files app, under **On My
  iPhone › Noter**. Removing the app removes it too.
- **Open a folder with notes** takes any folder from the Files app, such as an Obsidian vault.

You can change this later in **Settings**. Changing the folder does not move the notes; to move them, use the Files app.

## Today, Calendar, Notes and Boards

- **Today** has your tasks and, when you allow it, the events of your calendars. Type a task such as *Send offer tomorrow
  15:00*. Tap a circle to complete a task and **Undo** to take it back. Swipe a task to the left to move it to another day.
- **Calendar** shows a month with the tasks and events of the day you tap below it, a week, or the hours of one day. Swipe the days to
  go on. Hold a task among the hours to complete or move it. **+** adds a task on the chosen day, and tapping an hour twice adds one at
  that time.
- **Notes** has recent notes, folders and tags. Pull the list down to search. Hold a note to move it or put it in the trash.
- **Boards** show one column at a time. Swipe to the next one. Hold a card and
  move your finger to drag it, also to the next column at the side of the screen. Hold it still to edit, link or move it from a menu.

## Write

Notes look the same as on the Mac: signs of Markdown hide outside the paragraph you are writing in. Tap a checkbox to change
it and a link to open it. Tap a [recording](recording.md#listen) or a time in its transcript to listen. The buttons above the keyboard make a checkbox, a list, bold and italic text and a link to a note.

Type `/` for headings, quotes, a table, a date and more; the [commands](writing.md) are the same as on the Mac. **+** above the
keyboard has them too, without typing.

**+** above the keyboard adds photos, a new photo from the camera or files. You can also paste a copied picture. Noter puts a copy
in the folder `attachments` of your notes. A photo keeps what the camera wrote into it, such as the place, unless you turn that off
under **Options** when you choose it.

Tap the values under the title to change the properties of a note. The **…** menu has the version history.

## Graph

**Notes › Graph** shows notes as points and links as lines. The **…** menu of a note opens the graph around it. Move it with one
finger, make it larger with two, and tap twice to see everything. Tap a note to open it, or drag it to another place. The button in the
corner chooses what is shown, such as tags.

## Record

Tap the microphone in **Today**, above a note or in a meeting of your calendar. The recording and its transcript go into the
note, as on the Mac. The iPhone records only what its microphone hears, never phone calls or other apps.
The locked screen and the Dynamic Island show the recording, with buttons to pause and end it.
[More about recording](recording.md#on-the-iphone).

## Widgets

Hold the home screen, tap **Edit › Add Widget** and choose Noter.

- **Today** has what is due today and what is late, also on the locked screen. Tap a circle to complete a task, and again to take it
  back. The note gets it when you open Noter. If the task was changed on another device before that, it stays open and Noter tells you.
- **New** starts a task or a note.

## Save from other apps

Choose **Noter** in the share menu of another app to keep a text, a link or pictures. Change the title and text first when you like,
and choose a new note or the end of one you have. If Noter is not in the menu, tap **More** there and turn it on.

What you save waits on the phone, and Noter puts it into your notes when you open the app: only the app may write in your folder. When
something cannot be saved, for example because the note is still in iCloud, it waits for the next time. If the note is gone, Noter makes
a new one.

## Sync through iCloud Drive

1. On the Mac, put your notes folder in iCloud Drive and open it there in Noter.
2. On the iPhone, choose **Open a folder** and find the same folder in iCloud Drive.

Apple moves the files between your devices, so a change arrives after a moment, not at once.

- **A note that is not on the device yet** is marked *Not downloaded yet*. Noter asks for it and opens it when it arrives.
- **A note changed on both devices** is merged when one version only has more lines than the other. Otherwise Noter shows both and you
  choose what stays. Both versions are also in the version history.
- **The search index and the version history** stay on each device.

Apple can hold the keys to what is in iCloud Drive. It is end-to-end encrypted only when you turn on Advanced Data Protection for
your account. That is a setting of Apple, and Noter cannot check it.

Use one way of syncing for a folder: iCloud Drive or [Git](git-sync.md), not both.

## Not on the iPhone

- Git sync, the terminal and agents
- the sound of calls and other apps in a [recording](recording.md#on-the-iphone)
