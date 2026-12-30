# Recording

Noter records a meeting into its note and can write down what was said. It works for calls in any app and for people around
one table.

!!! warning "Tell the others"

    In many places the law requires that everyone agrees to be recorded. Noter reminds you before your first recording. It
    does not tell anyone for you.

## Record

| From | Where the recording goes |
|---|---|
| ⇧⌘R, the File menu or ⌘K › **Record a meeting** | a new note in the folder `Meetings` |
| An event in the [calendar](calendar.md) › **Record** | the note of this meeting, created when there is none |
| The microphone above a note, or `/record` in it | this note |

A bar with a red dot, the time and the sound level floats at the bottom of the window. Pause and stop are next to it. While
Noter records, an icon with **Stop recording** is also in the menu bar. You can close the window and go on.

macOS asks for the microphone the first time, and once more for the sound of the Mac. The sound of the Mac is everyone else
in a call. It needs macOS 14.4 or later and can be turned off in Settings › Recording.

**Use headphones in calls.** Without them your microphone hears the other people too, and their words can appear twice.

### When nothing is heard

Without permission, macOS gives silence instead of an error. Noter tells you when the microphone stays silent for 8 seconds
from the start, or the Mac for 15 seconds. Permissions are in System Settings › Privacy & Security, under **Microphone** and
**Screen & System Audio Recording**.

### If Noter quits or crashes

Quitting ends the recording and saves it in the note. After a crash or a power failure, Noter puts what was recorded into the note
when you open the same folder again. At most the last moment is missing. If the note is gone, the recording gets a new one.

### On the iPhone

A recording starts with the microphone above a note, in **Today**, or in a meeting of your calendar. The bar with the time, pause
and stop stays on every screen, and recording goes on while the iPhone is locked or you use another app.
The locked screen and the Dynamic Island show it too, with buttons to pause and end it, unless you turn off Live Activities for Noter.

- **Only the microphone is recorded.** iOS does not let any app record phone calls or the sound of other apps. For a call on
  speaker, record with a second device.
- **A phone call or another app can take the microphone.** Noter stops for that time and goes on when the microphone is free. iOS
  does not always give it back in the background, so open Noter after the call to be sure. The time of the call is not in the
  recording.
- **Closing Noter in the app switcher** works like a crash: the recording is put into the note when you open Noter again.
- **Keep Noter open for a long transcript.** iOS gives an app in the background about half a minute after a recording ends. A
  transcript that was not finished can be started again from the **…** menu of the note.
- You cannot listen to a recording while another one is being made.

## Transcribe

Choose the service in Settings › Recording.

| | On this Mac | OpenAI | ElevenLabs |
|---|---|---|---|
| Sent over the internet | nothing | the parts with speech | the whole recording |
| Needs | a model of about 483 MB | your key | your key |
| Who speaks in a call | Me, Others | Me, Others | Me, Others |
| Who speaks into one microphone | not told apart | not told apart | Speaker 1, Speaker 2… |
| Model | Parakeet v3 | `gpt-transcribe` | `scribe_v3` |

- **On this Mac** or **On this iPhone:** press **Download** in the settings. Nothing is downloaded before that. The model comes from
  huggingface.co and can be deleted in the same place. It was made by NVIDIA, is licensed under
  [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) and knows 25 European languages, with English and Polish.
- **Your own key:** the service charges your account. The key is kept only in the keychain of the device you typed it on. macOS may ask you to
  allow Noter to read it, also after an update.

A transcript is written when the recording ends. To do it yourself, turn that off and use **Transcribe** in the `⋯` menu of
the note or in ⌘K. The same command works later for any recording that has no transcript yet.

When it does not work, a message says why and offers to try again. The recording stays in the note in every case. A busy
service is asked up to four times before Noter gives up. You can stop a transcription at any time; the service may still charge for
what it already received.

## Summary and next steps

**Summary and next steps** is off at first. Who writes it is set in Settings › AI, see [Ask and AI](ai.md):

- **OpenAI:** the text of the transcript goes to OpenAI (`gpt-6-luna`) with your key, also when the transcript was made on this
  Mac.
- **Ollama:** a model on this Mac. Nothing is sent. A model can read about two hours of talking at once; for a longer
  transcript Noter tells you that it is too long.

The summary goes under the recording, and what somebody promised to do
becomes tasks under **Next steps**. Check both: a model can be wrong.

## Listen

Click a recording in a note to play it. Click a time in the transcript, such as **0:07 · Others**, to hear what was said then.
The paragraph being heard is marked, and the note scrolls along while you can see it.

The bar at the bottom pauses, goes back 10 seconds and changes the speed up to 2×. ⌥⌘P pauses and continues. Both sides of a
call are heard in both ears. To edit a line with a time, put the caret in it first; ⌘-click plays it then.

This works on the iPhone too.

## What is in the note

```markdown
## Next steps

- [ ] Ola sends the offer

## Recording 10:00

![[Recording 2026-12-30 10.00.00.m4a]]

### Summary

The offer goes out on Friday.

### Transcript

**0:04 · Me** Shall we start?

**0:07 · Others** Yes, the offer first.
```

Everything is plain text that you can edit. The sound is an m4a file in `attachments/`, about 29 MB for an hour of a call and
half of that for the microphone alone. In a call, the left side is your microphone and the right side is the Mac.

A new transcript never replaces what you or another program wrote meanwhile: the note goes through the same
[comparison](safety.md) as every other save.
