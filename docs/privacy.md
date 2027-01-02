# Privacy

Noter has no account, no advertising and no analytics. Its makers receive nothing about you or your notes.

## Where your notes are

Your notes are files in a folder you choose: on your device, in iCloud Drive, or in another app that keeps files. When the folder is in
iCloud Drive, Apple syncs it under [its own privacy policy](https://www.apple.com/legal/privacy/). The search index and the version history
stay on the device, outside that folder.

## When something leaves your device

Only when you turn it on:

| What you turn on | What is sent | To whom |
|---|---|---|
| Transcription by a service | the recording | the service you chose, with your own key |
| Summaries by a service | the transcript and your instructions | the service you chose, with your own key |
| Speech models on the device | a request for the file; no recording | huggingface.co |
| Encrypted sync (experimental) | encrypted notes | the server whose address you entered |
| Git sync on the Mac | the notes | the Git server of your repository |

The service you choose handles that data under its own policy and your agreement with it. With a model on your device, recordings
are not sent anywhere. Keys are kept in the keychain of the device.

## What Noter asks for

- **Microphone**: only while you record.
- **Calendars**: to show your events next to your tasks. Events are not sent anywhere.
- **Notifications**: reminders of your tasks, planned on the device.
- **Camera and photos**: only for pictures you add to a note.

You can refuse each one and use the rest of the app.

## Delete your data

Delete the notes in their folder. Removing the app from an iPhone also removes the index, the history and the notes kept on that
iPhone. Notes in iCloud Drive stay there. On the Mac the index and history are in `~/Library/Application Support/Noter`.

## Questions

Write in [the issues of the project](https://github.com/vstorm-co/noter/issues). They are public, so leave out private details. The source code is there too.
