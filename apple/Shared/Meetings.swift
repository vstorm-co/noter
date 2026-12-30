import Foundation
import NoterCore

/// What the user asked for before being reminded about the other people.
struct RecordingWish: Equatable {
    /// Nil makes a new note.
    let note: String?
}

/// Recording a meeting into its note. The recorder and the services know nothing about notes; this connects them.
protocol MeetingModel: NotesModel {
    var recorder: Recorder { get }
    var speech: SpeechSettings { get }
    var transcription: Transcription { get }
    /// A recording that waits until the user has read the reminder.
    var recordingWish: RecordingWish? { get set }
    var finishingRecording: Task<Void, Never>? { get set }
    /// Brings the note that was made for a recording on screen.
    func showMeeting(_ path: String) async
}

extension MeetingModel {
    func record(in note: String? = nil) async {
        guard vault != nil else { return }
        guard !recorder.isActive else { return message = tr("A recording is already running.") }
        guard recorder.reminded else { return recordingWish = RecordingWish(note: note) }
        await startRecording(in: note)
    }

    /// The user confirmed the reminder.
    func start(_ wish: RecordingWish) async {
        recordingWish = nil
        recorder.remind()
        await startRecording(in: wish.note)
    }

    private func startRecording(in note: String?) async {
        guard let folder = recordingsFolder else { return }
        // Otherwise the sound of the Mac would have it too.
        playback.pause()
        // The note comes after the microphone: without permission an empty one would stay behind.
        guard await recorder.start(for: note, in: folder), note == nil else { return }
        guard let path = await newNote(in: tr("Meetings"), title: RecordingText.noteTitle(at: .now), text: CalendarEvent.emptyMeeting) else { return }
        recorder.assign(note: path)
        await showMeeting(path)
    }

    /// Ends the recording and puts it into its note.
    func finishRecording(transcribing: Bool = true) async {
        // The app may be asked to quit while the file is still on its way into the vault.
        if let finishingRecording { return await finishingRecording.value }
        let task = Task {
            guard let draft = await recorder.stop(), let lock = draft.lock() else { return }
            await keep(draft, transcribing: transcribing && speech.isAutomatic)
            withExtendedLifetime(lock) {}
        }
        finishingRecording = task
        await task.value
        finishingRecording = nil
    }

    /// Recordings that were cut off by a crash or a power failure.
    func recoverRecordings() async {
        guard let folder = recordingsFolder else { return }
        for draft in RecordingDraft.left(in: folder) {
            guard let lock = draft.lock() else { continue }
            // The first packets come after a moment; before that there is nothing to keep.
            if (try? draft.audio.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) ?? 0 > 0 {
                if let note = await keep(draft, transcribing: false) { message = tr("A recording that was interrupted is now in “\(Self.title(of: note))”.") }
            } else {
                draft.delete()
            }
            withExtendedLifetime(lock) {}
        }
    }

    /// Transcribes a recording that the open note already links to.
    func transcribe(_ recording: String, in note: String) async {
        guard let vault, let found = await attempt({ try $0.resolveLink(from: note, target: recording, wiki: true) }) else { return }
        guard let found else { return message = tr("There is no such file: \(recording)") }
        transcription.add(Transcription.Job(recording: recording, audio: vault.appending(path: found), note: note))
    }

    /// Recordings of the open note that can be transcribed now.
    var recordingsToTranscribe: [String] {
        (document?.recordings ?? []).filter { !transcription.isBusy(with: $0) }
    }

    /// Finds the recordings that a menu offers to transcribe.
    func updateRecordings() async {
        guard let document else { return }
        let (path, text) = (document.path, document.base)
        let recordings = await Task.detached { RecordingText.withoutTranscript(in: text) }.value
        // The menu shows them, and it must not be drawn again after every save.
        if document.path == path, document.recordings != recordings { document.recordings = recordings }
    }

    /// Returns the note with the recording. The files of the draft are deleted only when the vault has it.
    @discardableResult
    private func keep(_ draft: RecordingDraft, transcribing: Bool) async -> String? {
        guard let vault else { return nil }
        let stored = await attempt(.writing(["attachments"])) { core in
            try RecordingFile.finish(draft.audio, into: draft.finished)
            return try core.addAttachment(fileName: draft.name, data: try Data(contentsOf: draft.finished, options: .mappedIfSafe))
        }
        guard let stored else { return nil }
        draft.delete()
        let name = Self.fileName(of: stored)
        let link: @Sendable (String) -> String = { RecordingText.adding(recording: name, at: draft.started, to: $0) }
        var note = draft.note
        if let path = note, await !change(path, link) { note = nil }
        if note == nil {
            // Deleted or renamed by another program. The recording still needs a place where it is found.
            note = await newNote(in: tr("Meetings"), title: RecordingText.noteTitle(at: draft.started), text: link(""))
        }
        guard let note else { return nil }
        if transcribing { transcription.add(Transcription.Job(recording: name, audio: vault.appending(path: stored), note: note)) }
        return note
    }

    private static func fileName(of path: String) -> String { path.split(separator: "/").last.map(String.init) ?? path }

    /// Next to the index of this vault, never in the synced folder.
    private var recordingsFolder: URL? { data?.appending(path: "recordings") }
}
