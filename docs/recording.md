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

### Choose the microphone and the sound

In Settings › Recording:

- **Input:** the microphone of the system, or one that you choose. If it is not connected, Noter uses the one of the system.
- **Output:** everything the Mac plays, or only what goes to one device. Choose your headphones to leave out music that plays on
  the speakers. If the device is not connected, everything is recorded.

A new choice counts from the next recording. On the iPhone, the system chooses the microphone.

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

Choose the service in Settings › AI.

| | On this Mac | A service with your key | Your own server |
|---|---|---|---|
| Sent over the internet | nothing | the parts with speech; the whole recording to ElevenLabs, Deepgram and AssemblyAI | the parts with speech, to your address |
| Needs | a downloaded model | a key | an address, and a key if the server asks for one |
| Who speaks in a call | Me, Others | Me, Others | Me, Others |

**Services:** OpenAI, ElevenLabs, Deepgram, AssemblyAI, Google Gemini, Mistral, Groq, xAI, Gladia, Together AI and DeepInfra.
ElevenLabs, Deepgram and AssemblyAI also tell people apart who speak into one microphone: Speaker 1, Speaker 2…

Your own server has to offer `audio/transcriptions` like OpenAI does. Many programs for Whisper can do that.

The service charges your account. The key is kept only in the keychain of the device you typed it on. macOS may ask you to
allow Noter to read it, also after an update.

### Models on this Mac or iPhone

Press **Download** next to a model. Nothing is downloaded before that. Models come from huggingface.co and can be deleted in the
same place. You can keep several and change between them.

| Model | Size | Languages | Good for |
|---|---|---|---|
| **Parakeet Ultra** (moondream) | 632 MB | 25 European | the best choice for most people |
| **Cohere Transcribe 2 Nano** (Cohere) | 455 MB | 14, also Arabic, Chinese, Japanese, Korean, Vietnamese | English, and languages outside Europe |
| **Parakeet v3** (NVIDIA) | 483 MB | 25 European | good, but Ultra makes fewer mistakes |
| **Parakeet Redux** (moondream) | 221 MB | 25 European | a disk that is almost full |
| **Parakeet v2** (NVIDIA) | 465 MB | English | meetings in English |

All of them know Polish except v2. On read Polish sentences, the maker of Ultra counted 5.5 wrong words in 100 for Ultra and 6.7 for v3.
A real meeting has noise and people who speak at once, so expect more. Cohere Nano and Redux need macOS 15 or iOS 18.

The Parakeet models are licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/), the one of Cohere under Apache 2.0.

### When it is written

A transcript is written when the recording ends. To do it yourself, turn that off and use **Transcribe** in the `⋯` menu of
the note or in ⌘K. The same command works later for any recording that has no transcript yet.

When it does not work, a message says why and offers to try again. The recording stays in the note in every case. A busy
service is asked up to four times before Noter gives up. You can stop a transcription at any time; the service may still charge for
what it already received.

## Summary and next steps

**Summary and next steps** is off at first. Turn it on in Settings › AI and choose who writes it, see [AI](ai.md). The text of the
transcript goes to that service, also when the transcript was made on this Mac. With Ollama or LM Studio nothing is sent.

A summary has these parts, and leaves out those with nothing to say:

- what it was about and what came of it,
- the main points, grouped by subject,
- **Decisions** that were clearly agreed,
- **Open questions**,
- **Next steps** as tasks, with the person who took them and a due date when a day was named.

It is written in the language of the meeting. Choose **Short**, **Normal** or **Detailed**, and add **Your instructions**, for example
your name, words that are often misheard, or what you always want to see. A long recording is read in parts, and one summary is
made from them.

Check the result: a model can be wrong.

## Listen

Click a recording in a note to play it. Click a time in the transcript, such as **0:07 · Others**, to hear what was said then.
The paragraph being heard is marked, and the note scrolls along while you can see it.

The bar at the bottom pauses, goes back 10 seconds and changes the speed up to 2×. ⌥⌘P pauses and continues. Both sides of a
call are heard in both ears. To edit a line with a time, put the caret in it first; ⌘-click plays it then.

This works on the iPhone too.

## What is in the note

```markdown
## Next steps

- [ ] Send the offer (Ola) 📅 2027-01-01

## Recording 10:00

![[Recording 2026-12-30 10.00.00.m4a]]

### Summary

The offer goes out on Friday, and the price stays.

**Offer**

- The old price of 40,000 stays because the scope is the same

**Decisions**

- The offer goes out before the call with the client

### Transcript

**0:04 · Me** Shall we start?

**0:07 · Others** Yes, the offer first.
```

Everything is plain text that you can edit. The sound is an m4a file in `attachments/`, about 29 MB for an hour of a call and
half of that for the microphone alone. In a call, the left side is your microphone and the right side is the Mac.

A new transcript never replaces what you or another program wrote meanwhile: the note goes through the same
[comparison](safety.md) as every other save.
